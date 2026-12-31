#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DEST="/Applications/UltraSidecar.app"
SUPPORT_DIR="$HOME/Library/Application Support/UltraSidecar"
LOG_DIR="$HOME/Library/Logs/UltraSidecar"
AGENT_DIR="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"
PY_BIN="$(command -v python3)"

echo "==> 1. Building Release binaries (UltraSidecarMac & UltraSidecarCLI)..."
(cd "$SCRIPT_DIR/MacApp" && swift build -c release)

echo "==> 2. Packaging $APP_DEST..."
rm -rf "$APP_DEST"
mkdir -p "$APP_DEST/Contents/MacOS" \
         "$APP_DEST/Contents/Resources/web-bridge/web" \
         "$SUPPORT_DIR/certs" \
         "$LOG_DIR" \
         "$AGENT_DIR"

cp "$SCRIPT_DIR/MacApp/.build/release/UltraSidecarMac" "$APP_DEST/Contents/MacOS/UltraSidecarMac"
cp "$SCRIPT_DIR/MacApp/.build/release/UltraSidecarCLI" "$APP_DEST/Contents/MacOS/UltraSidecarCLI"
cp "$SCRIPT_DIR/prototype/server.py" "$APP_DEST/Contents/Resources/web-bridge/server.py"
cp "$SCRIPT_DIR/prototype/web/index.html" "$APP_DEST/Contents/Resources/web-bridge/web/index.html"
if [ -f "$SCRIPT_DIR/website/assets/app-icon.icns" ]; then
    cp "$SCRIPT_DIR/website/assets/app-icon.icns" "$APP_DEST/Contents/Resources/AppIcon.icns"
fi
chmod +x "$APP_DEST/Contents/MacOS/UltraSidecarMac" \
         "$APP_DEST/Contents/MacOS/UltraSidecarCLI" \
         "$APP_DEST/Contents/Resources/web-bridge/server.py"

cat > "$APP_DEST/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>UltraSidecarMac</string>
    <key>CFBundleIdentifier</key>
    <string>com.ultrasidecar.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Bat</string>
    <key>CFBundleDisplayName</key>
    <string>Bat</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>UltraSidecar 需要通过本地网络（Bonjour）与 iPad 伴侣端通信以自动检测随航屏幕方位。</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_ultrasidecar._tcp</string>
    </array>
</dict>
</plist>
PLIST

echo "==> 3. Ad-hoc signing $APP_DEST..."
codesign --force --deep --sign - "$APP_DEST"
codesign --verify --deep --strict "$APP_DEST"

echo "==> 4. Installing LaunchAgents (auto-start on login)..."

MACAPP_PLIST="$AGENT_DIR/com.ultrasidecar.macapp.plist"
cat > "$MACAPP_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.ultrasidecar.macapp</string>
    <key>ProgramArguments</key>
    <array>
        <string>${APP_DEST}/Contents/MacOS/UltraSidecarMac</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${LOG_DIR}/macapp.log</string>
    <key>StandardErrorPath</key>
    <string>${LOG_DIR}/macapp.err.log</string>
</dict>
</plist>
EOF

WEB_PLIST="$AGENT_DIR/com.ultrasidecar.webbridge.plist"
cat > "$WEB_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.ultrasidecar.webbridge</string>
    <key>ProgramArguments</key>
    <array>
        <string>${PY_BIN}</string>
        <string>-u</string>
        <string>${APP_DEST}/Contents/Resources/web-bridge/server.py</string>
        <string>--port</string>
        <string>8443</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>ULTRASIDECAR_CLI</key>
        <string>${APP_DEST}/Contents/MacOS/UltraSidecarCLI</string>
        <key>ULTRASIDECAR_CERT_DIR</key>
        <string>${SUPPORT_DIR}/certs</string>
    </dict>
    <key>WorkingDirectory</key>
    <string>${SUPPORT_DIR}</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${LOG_DIR}/server.log</string>
    <key>StandardErrorPath</key>
    <string>${LOG_DIR}/server.err.log</string>
</dict>
</plist>
EOF

launchctl bootout "gui/${UID_NUM}" "$MACAPP_PLIST" 2>/dev/null || true
launchctl bootout "gui/${UID_NUM}" "$WEB_PLIST" 2>/dev/null || true
launchctl bootstrap "gui/${UID_NUM}" "$MACAPP_PLIST"
launchctl bootstrap "gui/${UID_NUM}" "$WEB_PLIST"

echo "==> Installation complete!"
echo "    App Bundle  : $APP_DEST"
echo "    Menu Bar    : com.ultrasidecar.macapp (Bonjour _ultrasidecar._tcp)"
echo "    Web Bridge  : com.ultrasidecar.webbridge (HTTPS port 8443)"
echo "    Logs        : $LOG_DIR"
