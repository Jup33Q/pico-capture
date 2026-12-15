#!/bin/bash
# pico-capture 设备文件链路集成测试（无头，不弹 GUI）。
# 用与 GUI 相同的 DeviceService / DeviceModel 代码跑全链路：
#   devices → 检索目录 → 列文件 → files push 测试文件 → 列表（可见）→
#   files pull → DeviceModel.deleteEntries → 列表与 files ls 双重复核（已消失）。
# 前置条件：一台已连接并授权调试的 PICO 设备；node + pico-cli 已安装。
# 运行日志与 GUI 共用 ~/Desktop/PicoCaptures/app.log（devtest OK/FAIL/PASS 行）。
# 用法：./scripts/devtest.sh
set -euo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export TMPDIR="${TMPDIR:-/tmp}"
MC="$DIR/.build/modcache"
PLUGINS="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
BIN="$DIR/build/picocap-devtest"
mkdir -p "$MC" "$DIR/build"

echo "==> 编译 devtest 二进制（DeviceFiles.swift 全量，含 DeviceModel 状态机）"
# -plugin-path 与 build.sh 一致：@Observable/SwiftUI 宏插件在沙箱环境下需要显式路径。
xcrun --sdk macosx swiftc -module-cache-path "$MC" -plugin-path "$PLUGINS" -O \
  "$DIR/Sources/CaptureCore.swift" \
  "$DIR/Sources/DeviceFiles.swift" \
  "$DIR/Sources/DevTestMain.swift" \
  -o "$BIN"

echo "==> 运行设备文件链路集成测试"
"$BIN"