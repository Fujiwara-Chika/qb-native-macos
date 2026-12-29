#!/bin/bash
# 组装一个可双击运行的 .app（SwiftPM 只产出裸可执行文件，没有 bundle 就没有 Dock 图标和菜单栏归属）
# 每次调用同时产出 App 与 DMG，图标复用已安装 qBittorrent 的现有图标。
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-debug}"
APP="build/BTUIProbe.app"
BIN=".build/${CONFIG}/BTUIProbe"
VERSION_FILE="build/.build_number"
QBT_ICON="/Applications/qbittorrent.app/Contents/Resources/qbittorrent_mac.icns"

mkdir -p build
if [[ ! -f "$VERSION_FILE" ]]; then
  echo 0 > "$VERSION_FILE"
fi
BUILD_NUMBER=$(( $(cat "$VERSION_FILE") + 1 ))
echo "$BUILD_NUMBER" > "$VERSION_FILE"

echo "==> swift build -c ${CONFIG}"
swift build -c "${CONFIG}"

echo "==> 组装 ${APP}（build ${BUILD_NUMBER}）"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BTUIProbe"

if [[ -f "$QBT_ICON" ]]; then
  cp "$QBT_ICON" "$APP/Contents/Resources/qbittorrent_mac.icns"
else
  echo "（未找到 ${QBT_ICON}，跳过图标复制）"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>qBittorrent</string>
    <key>CFBundleDisplayName</key>     <string>qBittorrent</string>
    <key>CFBundleIdentifier</key>      <string>local.probe.btui</string>
    <key>CFBundleExecutable</key>      <string>BTUIProbe</string>
    <key>CFBundleDevelopmentRegion</key> <string>zh_CN</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh_CN</string>
    </array>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>0.1</string>
    <key>CFBundleVersion</key>         <string>${BUILD_NUMBER}</string>
    <key>CFBundleIconFile</key>        <string>qbittorrent_mac.icns</string>
    <key>CFBundleIconName</key>        <string>qBittorrent</string>
    <key>LSMinimumSystemVersion</key>  <string>14.0</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
</dict>
</plist>
PLIST

# ad-hoc 签名，避免本地运行时被 Gatekeeper 反复拦
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "（ad-hoc 签名失败，直接跑裸二进制也行）"

echo "==> 打包 DMG"
DMG_STAGE="build/dmg-stage"
DMG="build/BTUIProbe-0.1-b${BUILD_NUMBER}.dmg"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP" "$DMG_STAGE/"
ln -sfn /Applications "$DMG_STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "qBittorrent" -srcfolder "$DMG_STAGE" -ov -format UDZO -imagekey zlib-level=9 -fs HFS+ "$DMG"

echo "==> 校验 DMG"
hdiutil verify "$DMG"

echo "==> 完成: $APP"
echo "==> 完成: $DMG"
