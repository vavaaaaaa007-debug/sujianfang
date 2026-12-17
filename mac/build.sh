#!/bin/zsh
# 编译「速剪坊.app」（Mac 版）
# 用法：./build.sh            → 生成 build/速剪坊.app
#      OUT=/某处/速剪坊.app ./build.sh   → 生成到指定位置
# 同时编译 Apple 芯片（arm64）和 Intel（x86_64），合成一个通用版，两种 Mac 都能用
set -e
ROOT="${0:A:h}"
OUT="${OUT:-$ROOT/build/速剪坊.app}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

SOURCES=("$ROOT"/Sources/main.swift "$ROOT"/Sources/FCPXML.swift "$ROOT"/Sources/Regen.swift "$ROOT"/Sources/Make.swift \
         "$ROOT"/Sources/Subs.swift "$ROOT"/Sources/MakeBridge.swift "$ROOT"/Sources/VKSub.swift \
         "$ROOT"/Sources/WebServer.swift "$ROOT"/Sources/HePai.swift)

# 只换掉里面的内容，不删 .app 本身：删了重建会让程序坞里固定的图标失效
rm -rf "$OUT/Contents"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"

echo "编译 Apple 芯片版…"
xcrun swiftc -O -target arm64-apple-macos12.0 "${SOURCES[@]}" -o "$TMP/arm64"
echo "编译 Intel 版…"
xcrun swiftc -O -target x86_64-apple-macos12.0 "${SOURCES[@]}" -o "$TMP/x86_64"
lipo -create "$TMP/arm64" "$TMP/x86_64" -output "$OUT/Contents/MacOS/速剪坊"

cp "$ROOT/Resources/index.html" "$ROOT/Resources/vk-presets.js" "$ROOT/Resources/速剪坊导入.lua" "$OUT/Contents/Resources/"
cp "$ROOT"/Resources/fonts/*.ttf "$OUT/Contents/Resources/"

# 图标
xcrun swift "$ROOT/icon.swift" "$TMP/icon.png"
mkdir -p "$TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$OUT/Contents/Resources/AppIcon.icns"

VERSION="${APP_VERSION:-1.0}"
cat > "$OUT/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>速剪坊</string>
  <key>CFBundleDisplayName</key><string>速剪坊</string>
  <key>CFBundleIdentifier</key><string>local.animation.quickreview</string>
  <key>CFBundleExecutable</key><string>速剪坊</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>视频或文件夹</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.folder</string><string>public.movie</string></array>
  </dict></array>
</dict></plist>
EOF

# 临时签名（没有开发者证书时用）；有证书的话把 - 换成证书名，再做公证
codesign --force --deep -s - "$OUT"
echo "已生成：$OUT"
