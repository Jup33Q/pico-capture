#!/bin/bash
# 构建 picocap CLI 与 PicoCap.app（SwiftUI）。
# 使用 Xcode 工具链（CLT 的编译器与 SDK 版本不匹配），模块缓存放在项目内以避开沙箱限制。
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
# 沙箱环境下 swift-plugin-server（SwiftUI 宏插件）需要可写的临时目录与显式插件路径
export TMPDIR="${TMPDIR:-/tmp}"
MC="$DIR/.build/modcache"
PLUGINS="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
BIN="$DIR/build"
mkdir -p "$MC" "$BIN"

echo "==> 编译 picocap CLI"
xcrun --sdk macosx swiftc -module-cache-path "$MC" -O \
  "$DIR/Sources/CaptureCore.swift" \
  "$DIR/Sources/main.swift" \
  -o "$BIN/picocap"

echo "==> 编译 PicoCap.app"
APP="$BIN/PicoCap.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun --sdk macosx swiftc -module-cache-path "$MC" -plugin-path "$PLUGINS" -O \
  "$DIR/Sources/CaptureCore.swift" \
  "$DIR/Sources/DeviceFiles.swift" \
  "$DIR/Sources/PicoCapApp.swift" \
  -o "$APP/Contents/MacOS/PicoCap"

cat > "$APP/Contents/PrivacyInfo.xcprivacy" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSPrivacyTracking</key><false/>
    <key>NSPrivacyTrackingDomains</key><array/>
    <key>NSPrivacyCollectedDataTypes</key><array/>
</dict>
</plist>
PLIST

# 应用图标：优先用仓库内预生成的 assets/PicoCap.icns；缺失时尝试现场生成。
if [ -f "$DIR/assets/PicoCap.icns" ]; then
  cp "$DIR/assets/PicoCap.icns" "$APP/Contents/Resources/PicoCap.icns"
elif command -v python3 >/dev/null 2>&1; then
  echo "==> 生成应用图标"
  (cd "$DIR" && python3 tools/make_icon.py --iconset) || true
  [ -f "$DIR/assets/PicoCap.icns" ] && cp "$DIR/assets/PicoCap.icns" "$APP/Contents/Resources/PicoCap.icns"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>PicoCap</string>
    <key>CFBundleDisplayName</key><string>PicoCap</string>
    <key>CFBundleIdentifier</key><string>com.jup33q.picocap</string>
    <key>CFBundleExecutable</key><string>PicoCap</string>
    <key>CFBundleIconFile</key><string>PicoCap</string>
    <key>CFBundleVersion</key><string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
PLIST

echo "完成：$BIN/picocap 与 $APP"
