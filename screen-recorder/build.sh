#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# 无需私人证书或钥匙串。可通过 SIGN_IDENTITY 指定已安装的签名身份。
APP_NAME="录屏助手"
EXE="ScreenRecorder"
ARCH="$(uname -m)"
DIST="$PWD/dist"
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/screen-recorder.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
mkdir -p "$DIST" "$CLANG_MODULE_CACHE_PATH"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="$STAGING/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXE" "$APP/Contents/MacOS/$EXE"
cp Resources/Info.plist "$APP/Contents/Info.plist"
swift Scripts/make_icon.swift "$STAGING/AppIcon.iconset"
iconutil -c icns "$STAGING/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BASENAME="ScreenRecorder-$VERSION-$ARCH"
# .app 仅放临时目录，避免开发目录内留下多份启动台图标。
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$BASENAME.zip"
mkdir "$STAGING/image"
cp -R "$APP" "$STAGING/image/"
ln -s /Applications "$STAGING/image/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING/image" -ov -format UDZO "$DIST/$BASENAME.dmg"
(cd "$DIST" && shasum -a 256 "$BASENAME.zip" "$BASENAME.dmg" > "$BASENAME.sha256")
echo "构建完成：$DIST/$BASENAME.dmg"
