#!/usr/bin/env python3
"""
UltraSidecar Web Bridge Server
- TDM 17.8-19.3 kHz acoustic positioning
- Auto Mac volume boost & restore during measurement
- CoreGraphics Sidecar automatic display arrangement
- Sidecar connection watcher + SSE auto-trigger push
- Boot-safe LAN IP wait for macOS LaunchAgent auto-start
"""

import argparse
import http.server
import json
import os
import queue
import socket
import ssl
import subprocess
import tempfile
import threading
import time
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent
WORKSPACE_DIR = ROOT_DIR.parent
WEB_DIR = ROOT_DIR / "web"
CERT_DIR = ROOT_DIR / "certs"
CLI_RELEASE = WORKSPACE_DIR / "MacApp" / ".build" / "release" / "UltraSidecarCLI"
CLI_DEBUG = WORKSPACE_DIR / "MacApp" / ".build" / "debug" / "UltraSidecarCLI"


def resolve_cli() -> Path:
    if CLI_RELEASE.exists():
        return CLI_RELEASE
    if CLI_DEBUG.exists():
        return CLI_DEBUG
    raise SystemExit("Error: UltraSidecarCLI not found. Build MacApp first.")


def get_lan_ip(wait_seconds: int = 15) -> str:
    deadline = time.time() + wait_seconds
    while True:
        try:
            out = subprocess.check_output(["ipconfig", "getifaddr", "en0"], text=True).strip()
            if out and not out.startswith("127."):
                return out
        except Exception:
            pass
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
            s.close()
            if ip and not ip.startswith("127."):
                return ip
        except Exception:
            pass
        if time.time() >= deadline:
            return "127.0.0.1"
        time.sleep(1.0)


def ensure_tls_cert(lan_ip: str) -> tuple[Path, Path]:
    CERT_DIR.mkdir(parents=True, exist_ok=True)
    cert_path = CERT_DIR / "cert.pem"
    key_path = CERT_DIR / "key.pem"
    ip_marker = CERT_DIR / "ip.txt"

    if cert_path.exists() and key_path.exists() and ip_marker.exists():
        if ip_marker.read_text().strip() == lan_ip:
            return cert_path, key_path

    san = f"DNS:localhost,IP:127.0.0.1,IP:{lan_ip}"
    cmd = [
        "/usr/bin/openssl",
        "req",
        "-x509",
        "-newkey",
        "rsa:2048",
        "-keyout",
        str(key_path),
        "-out",
        str(cert_path),
        "-days",
        "365",
        "-nodes",
        "-subj",
        f"/CN={lan_ip}",
        "-addext",
        f"subjectAltName={san}",
    ]
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    ip_marker.write_text(lan_ip)
    return cert_path, key_path


def run_cli(cli_path: Path, args: list[str], timeout: float = 10.0) -> dict:
    proc = subprocess.run(
        [str(cli_path)] + args,
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if proc.returncode != 0:
        raise RuntimeError(proc.stderr.strip() or f"UltraSidecarCLI exited with {proc.returncode}")
    return json.loads(proc.stdout.strip())


class EventHub:
    """Thread-safe SSE broadcaster for Sidecar connection auto-triggering."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._subscribers: list[queue.Queue] = []
        self.trigger_seq: int = 0
        self.last_trigger_ts: float = 0.0
        self.last_sidecar_name: str | None = None

    def subscribe(self) -> queue.Queue:
        q: queue.Queue = queue.Queue(maxsize=16)
        with self._lock:
            self._subscribers.append(q)
        return q

    def unsubscribe(self, q: queue.Queue) -> None:
        with self._lock:
            if q in self._subscribers:
                self._subscribers.remove(q)

    def broadcast(self, event: str, payload: dict) -> None:
        with self._lock:
            if event == "trigger":
                self.trigger_seq += 1
                self.last_trigger_ts = time.time()
                payload = {**payload, "seq": self.trigger_seq, "ts": self.last_trigger_ts}
            dead = []
            for q in self._subscribers:
                try:
                    q.put_nowait((event, payload))
                except queue.Full:
                    dead.append(q)
            for q in dead:
                self._subscribers.remove(q)


def start_sidecar_watcher(cli_path: Path, hub: EventHub) -> None:
    def loop() -> None:
        prev_connected = False
        # Seed initial state without spurious trigger on boot
        try:
            init_info = run_cli(cli_path, ["device-info"])
            prev_connected = bool(init_info.get("sidecarName"))
            hub.last_sidecar_name = init_info.get("sidecarName")
        except Exception:
            pass

        while True:
            time.sleep(2.0)
            try:
                info = run_cli(cli_path, ["device-info"])
                sidecar_name = info.get("sidecarName")
                connected = bool(sidecar_name)
                hub.last_sidecar_name = sidecar_name

                if connected and not prev_connected:
                    print(f"[{time.strftime('%H:%M:%S')}] Sidecar 已连接 ({sidecar_name}) -> 自动触发测位")
                    hub.broadcast("trigger", {"reason": "sidecar_connected", "sidecarName": sidecar_name})
                elif not connected and prev_connected:
                    print(f"[{time.strftime('%H:%M:%S')}] Sidecar 已断开")
                    hub.broadcast("status", {"sidecarName": None})

                prev_connected = connected
            except Exception as e:
                print(f"[{time.strftime('%H:%M:%S')}] Sidecar watcher error: {e}")

    t = threading.Thread(target=loop, daemon=True)
    t.start()


class UltrasonicHandler(http.server.BaseHTTPRequestHandler):
    server_version = "UltraSidecarWeb/1.1"
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args) -> None:
        print(f"[{time.strftime('%H:%M:%S')}] {self.address_string()} - {format % args}")

    def send_json(self, data: dict, status: int = 200) -> None:
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        if self.path in ("/", "/index.html"):
            body = (WEB_DIR / "index.html").read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        elif self.path == "/api/info":
            try:
                dev = run_cli(self.server.cli_path, ["device-info"])
                dev["lanIp"] = self.server.lan_ip
                dev["port"] = self.server.server_port
                dev["triggerSeq"] = self.server.hub.trigger_seq
                dev["lastTriggerTs"] = self.server.hub.last_trigger_ts
                self.send_json(dev)
            except Exception as e:
                self.send_json({"error": str(e)}, status=500)

        elif self.path == "/api/events":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "keep-alive")
            self.end_headers()

            q = self.server.hub.subscribe()
            try:
                # Initial hello with current sidecar status
                hello = json.dumps({
                    "sidecarName": self.server.hub.last_sidecar_name,
                    "triggerSeq": self.server.hub.trigger_seq,
                }, ensure_ascii=False)
                self.wfile.write(f"event: status\ndata: {hello}\n\n".encode("utf-8"))
                self.wfile.flush()

                while True:
                    try:
                        ev, payload = q.get(timeout=15.0)
                        msg = f"event: {ev}\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"
                        self.wfile.write(msg.encode("utf-8"))
                        self.wfile.flush()
                    except queue.Empty:
                        self.wfile.write(b": heartbeat\n\n")
                        self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            finally:
                self.server.hub.unsubscribe(q)
        else:
            self.send_error(404, "Not Found")

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length", "0"))
        if self.path == "/api/trigger":
            self.server.hub.broadcast("trigger", {"reason": "manual_api", "sidecarName": self.server.hub.last_sidecar_name})
            self.send_json({"ok": True, "seq": self.server.hub.trigger_seq})

        elif self.path == "/api/emit":
            try:
                raw = self.rfile.read(length) if length > 0 else b"{}"
                payload = json.loads(raw.decode("utf-8"))
                gain = float(payload.get("gain", 0.55))
                delay_ms = float(payload.get("delay_ms", 120))
                boost_volume = bool(payload.get("boost_volume", True))
                target_volume = float(payload.get("target_volume", 0.85))
                prefer_builtin = bool(payload.get("prefer_builtin", True))

                if delay_ms > 0:
                    time.sleep(min(delay_ms, 1000.0) / 1000.0)

                args = [
                    "emit",
                    "--gain", f"{gain:.3f}",
                    "--boost-volume", "1" if boost_volume else "0",
                    "--target-volume", f"{target_volume:.2f}",
                ]
                if not prefer_builtin:
                    args.append("--default-device")
                with self.server.emit_lock:
                    res = run_cli(self.server.cli_path, args)
                self.send_json(res)
            except Exception as e:
                self.send_json({"ok": False, "error": str(e)}, status=500)

        elif self.path == "/api/analyze":
            if length <= 0 or length > 20 * 1024 * 1024:
                self.send_json({"error": f"Invalid PCM payload size: {length}"}, status=400)
                return
            try:
                pcm_bytes = self.rfile.read(length)
                sr = float(self.headers.get("X-Sample-Rate", "48000"))
                auto_arrange = self.headers.get("X-Auto-Arrange", "1")
                yaw_delta = self.headers.get("X-Yaw-Delta-Deg")
                pitch_deg = self.headers.get("X-Pitch-Deg")
                altitude_delta = self.headers.get("X-Altitude-Delta-M")
                with tempfile.NamedTemporaryFile(suffix=".f32", delete=False) as tf:
                    tf.write(pcm_bytes)
                    tmp_path = tf.name
                try:
                    cli_args = ["analyze", tmp_path, "--sample-rate", f"{sr:.1f}", "--auto-arrange", auto_arrange]
                    if yaw_delta is not None:
                        cli_args += ["--yaw-delta", str(float(yaw_delta))]
                    if pitch_deg is not None:
                        cli_args += ["--pitch-deg", str(float(pitch_deg))]
                    if altitude_delta is not None:
                        cli_args += ["--altitude-delta", str(float(altitude_delta))]
                    res = run_cli(self.server.cli_path, cli_args)
                finally:
                    os.unlink(tmp_path)

                moved_str = " [已自动排屏]" if res.get("sidecarMoved") else ""
                vpos = res.get("verticalPosition")
                v_str = f" v={vpos}" if vpos and vpos != "unknown" else ""
                p_str = f" pitch={res['pitchDeg']:+.1f}°" if res.get("pitchDeg") is not None else ""
                print(
                    f"  => Result: {res['position'].upper():9s}{v_str}{p_str} | "
                    f"Δt={res['deltaMs']:+.3f}ms (Δn={res['deltaSamples']:+.2f}) | "
                    f"SNR L={res['snrLeft']:.1f} R={res['snrRight']:.1f} | "
                    f"pairs={res['validPulses']}/3 conf={res['confidence']:.2f}{moved_str}"
                )
                self.send_json(res)
            except Exception as e:
                self.send_json({"error": str(e)}, status=500)
        else:
            self.send_error(404, "Not Found")


class ReusableThreadingHTTPServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True
    lan_ip: str = "127.0.0.1"
    cli_path: Path = CLI_RELEASE
    hub: EventHub = EventHub()
    emit_lock: threading.Lock = threading.Lock()


def main() -> None:
    parser = argparse.ArgumentParser(description="UltraSidecar Web Bridge Server")
    parser.add_argument("--port", type=int, default=8443, help="HTTPS port (default: 8443)")
    parser.add_argument("--host", type=str, default="0.0.0.0", help="Bind host (default: 0.0.0.0)")
    args = parser.parse_args()

    cli_path = resolve_cli()
    lan_ip = get_lan_ip(wait_seconds=15)
    cert_path, key_path = ensure_tls_cert(lan_ip)

    hub = EventHub()
    start_sidecar_watcher(cli_path, hub)

    httpd = ReusableThreadingHTTPServer((args.host, args.port), UltrasonicHandler)
    httpd.lan_ip = lan_ip
    httpd.cli_path = cli_path
    httpd.hub = hub

    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(certfile=str(cert_path), keyfile=str(key_path))
    httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)

    dev = run_cli(cli_path, ["device-info"])
    print("=" * 68)
    print("  UltraSidecar — 开机自启 + 随航连接自动测位 + 自动排屏")
    print("=" * 68)
    print(f"  iPad Safari URL : https://{lan_ip}:{args.port}")
    print(f"  Built-in Speaker: {dev.get('builtInName') or 'Not found'}")
    print(f"  Sidecar Display : {dev.get('sidecarName') or '未检测到 (连接后将自动触发测位)'}")
    print(f"  Acoustic Engine : {dev.get('mode')}")
    print("=" * 68)

    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nServer stopped.")


if __name__ == "__main__":
    main()
