#!/bin/bash
set -e

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/dist/PureMusic.app"
RES="$ROOT/Resources"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# 1. 常驻后台播放内核（彻底不链接 SwiftUI / CoreText / ImageCache）
swiftc \
  -O \
  -target arm64-apple-macosx14.0 \
  -parse-as-library \
  -framework AppKit \
  -framework AVFoundation \
  -framework MediaPlayer \
  -framework Security \
  -framework QuartzCore \
  "$ROOT/Sources/Shared/Models.swift" \
  "$ROOT/Sources/Shared/IPCProtocol.swift" \
  "$ROOT/Sources/Core/NeteaseCrypto.swift" \
  "$ROOT/Sources/Core/NeteaseAPI.swift" \
  "$ROOT/Sources/Core/PlayerEngine.swift" \
  "$ROOT/Sources/Core/StatusBarPlayerView.swift" \
  "$ROOT/Sources/Core/CoreMain.swift" \
  -o "$APP/Contents/MacOS/PureMusic"

# 2. 按需拉起的前台 UI 进程（关窗 10 秒后完全退出释放 SwiftUI / Metal 内存）
swiftc \
  -O \
  -target arm64-apple-macosx14.0 \
  -parse-as-library \
  -framework AppKit \
  -framework SwiftUI \
  "$ROOT/Sources/Shared/Models.swift" \
  "$ROOT/Sources/Shared/IPCProtocol.swift" \
  "$ROOT/Sources/UI/AppIcons.swift" \
  "$ROOT/Sources/UI/ImageCache.swift" \
  "$ROOT/Sources/UI/PlayerStore.swift" \
  "$ROOT/Sources/UI/ContentView.swift" \
  "$ROOT/Sources/UI/UIMain.swift" \
  -o "$APP/Contents/MacOS/PureMusicUI"

cp "$RES/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$RES/tray-icon.png" "$APP/Contents/Resources/tray-icon.png"
cp "$RES/tray-icon@2x.png" "$APP/Contents/Resources/tray-icon@2x.png"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>PureMusic</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.puremusic.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>PureMusic</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "Built: $APP"
du -sh "$APP"
echo "--- Core linked frameworks ---"
otool -L "$APP/Contents/MacOS/PureMusic" | grep -E "SwiftUI|AVFoundation|AppKit" || true
