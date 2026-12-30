# UltraSidecar

[中文](README.md) | [English](README_EN.md) · [Showcase & Download Site](https://fanghaorui1123-del.github.io/UltraSidecar/)

<p align="center">
  <img src="website/assets/app-cover.png" alt="UltraSidecar Cover" width="100%" />
</p>

**Zero-hardware spatial positioning and automatic Sidecar display arrangement for MacBook and iPad.** UltraSidecar emits time-division multiplexed (TDM) ultrasonic chirps (`17.8–19.3 kHz`) from the MacBook's built-in stereo speakers, measures differential Time Difference of Arrival (TDOA) on the iPad's single microphone, fuses screen tilt and optional barometric elevation (`CMAltimeter`), and automatically rearranges your Sidecar display to the **left, right, top (above), or bottom (below)** using macOS CoreGraphics.

## Key Features

- **Same-Band TDM Ultrasonic TDOA (Clock-Sync-Free)**: Empirical testing showed steep iPad microphone roll-off above `19.5 kHz`. By emitting Left at `t = 0` and Right at `t = +100 ms` in the same `17.8–19.3 kHz` linear chirp band from a single stereo DAC (3 pairs per measurement), both channels achieve symmetric SNR with zero cross-device clock synchronization required.
- **Multipath-Resistant DSP (`Accelerate/vDSP`)**: Single-pass FFT analytic matched filtering with a Hamming-weighted reference (suppressing sidelobes to `-42 dB`), first-arrival envelope peak detection with parabolic sub-sample interpolation, and strict gating (`≥ 2/3` valid pairs, inter-pair spread `≤ 0.25 ms`) before moving the display.
- **Above vs. Below Vertical Fusion**: Two horizontal laptop speakers are cylindrically symmetric and cannot resolve elevation alone. UltraSidecar combines orientation-independent gravity pitch (`pitchDeg`: `0°` upright, `+90°` flat) with `CMAltimeter` relative elevation change (`Δh`) to split centered placement into **top** and **bottom** (and annotate **above/below Mac** when placed left or right).
- **Persistent Full-Duplex Background Keep-Alive (Sidecar / Continuity Safe)**: On iPadOS, the companion keeps a single persistent full-duplex `AVAudioEngine` + zero-allocation idle tap warm across measurements so IMU-triggered background captures never re-call `AVAudioSession.setActive(true)` while Sidecar/Continuity holds focus (avoiding `OSStatus 560557684` / `!int`).
- **Safe Native macOS Integration**: Locks strictly to the MacBook's built-in stereo speakers (even when AirPods are connected), serializes emission with temporary volume boost and guaranteed restore, targets explicit `Sidecar`/`iPad` displays only (never HDMI/USB-C monitors), uses `.forSession` arrangement, and includes one-click layout undo.
- **Zero Third-Party Dependencies**: Built entirely with native Apple frameworks under Swift 6 strict concurrency.

## Project Structure

```text
.
├── MacApp/                              # Native macOS Menu Bar host, UltraSidecarCore & CLI (SwiftPM)
├── iPadApp/                             # Native iPadOS SwiftUI companion (IMU + barometer + keep-alive)
├── prototype/                           # Zero-install HTTPS bridge & iPad Safari web client
├── website/                             # Bilingual showcase & download site (app icon, cover, docs)
├── install_mac.sh                       # Packages /Applications/UltraSidecar.app & LaunchAgents
└── .github/workflows/build-ipad-ipa.yml # Cross-platform verification & unsigned IPA cloud build
```

## Quick Start

### 1. macOS Host (Build & Test)
```bash
cd MacApp
swift build -c release
swift run UltraSidecarSelfTest               # Runs all 16 checks (DSP, fusion, protocol, geometry, speaker)
swift run UltraSidecarSelfTest --pure-only   # Skips hardware speaker check for headless CI
.build/release/UltraSidecarMac               # Launch Menu Bar host (for iPadOS companion)
```
Or run `./install_mac.sh` to build, ad-hoc sign, install `/Applications/UltraSidecar.app`, and register login LaunchAgents.

### 2. Zero-Install Safari Web Bridge
```bash
cd MacApp && swift build -c release --product UltraSidecarCLI && cd ..
python3 prototype/server.py --port 8443
```
Open `https://<Mac-LAN-IP>:8443` in iPad Safari, trust the local self-signed certificate, and grant microphone and motion permissions. (Note: iPadOS suspends background Safari under Sidecar; use the native iPadOS app for background IMU triggers.)

### 3. iPadOS Companion App (No Local Xcode Needed)
1. Download `UltraSidecarCompanion.ipa` from [Releases](https://github.com/fanghaorui1123-del/UltraSidecar/releases) or **Actions → Build & Verify UltraSidecar**.
2. Install using [Sideloadly](https://sideloadly.io/) with your personal Apple ID (no jailbreak, AppleCare+ safe).
3. On iPad, trust your Apple ID in **Settings → General → VPN & Device Management** (and enable **Developer Mode** if prompted).
4. Open **UltraSidecar**, grant Local Network, Microphone, and Motion permissions, enable **Background Keep-Alive** and **Auto IMU Trigger**, then switch into Sidecar.

## Safety & Limitations

- `17.8–19.3 kHz` may still be faintly audible to younger ears or at close range/high volume.
- The native Bonjour + TCP protocol targets trusted personal LANs and does not yet implement pairing or mutual TLS—avoid public Wi-Fi with auto-arrange or remote triggering enabled.
- Two horizontal speakers measure left/right path difference only; top/bottom placement depends on screen pitch and optional barometer delta (`CMAltimeter`).
