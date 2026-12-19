#!/bin/bash
# macOS derlemesi (depo içinden): gh-mac + gh-capture + Swift uygulaması -> dist-mac/
# Kullanım: bash scripts/build_mac.sh [surum]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VER="${1:-${APP_VERSION:-dev}}"
WORK="$ROOT/dist-mac/work"; DIST="$ROOT/dist-mac"
rm -rf "$DIST"; mkdir -p "$WORK"

echo "== Rust (arm64 + x86_64)"
cd "$ROOT/rust"
for T in aarch64-apple-darwin x86_64-apple-darwin; do
  rustup target add "$T" >/dev/null 2>&1 || true
  cargo build --release -p gh-mac --target "$T"
done
lipo -create -output "$WORK/gh-mac" target/aarch64-apple-darwin/release/gh-mac target/x86_64-apple-darwin/release/gh-mac

echo "== Swift (arm64 + x86_64)"
for A in arm64 x86_64; do
  swiftc -O -target "$A-apple-macos13.0" "$ROOT/mac/gh-capture.swift" -o "$WORK/gh-capture-$A"
  swiftc -O -target "$A-apple-macos13.0" "$ROOT/mac/GenshinHelperMac.swift" -o "$WORK/app-$A"
done
lipo -create -output "$WORK/gh-capture" "$WORK/gh-capture-arm64" "$WORK/gh-capture-x86_64"
lipo -create -output "$WORK/app" "$WORK/app-arm64" "$WORK/app-x86_64"

echo "== Uygulama paketi"
APP="$DIST/Genshin Helper Mac.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$WORK/app" "$APP/Contents/MacOS/GenshinHelperMac"
cp "$WORK/gh-mac" "$WORK/gh-capture" "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Genshin Helper Mac</string>
<key>CFBundleIdentifier</key><string>com.ghmac.helper</string>
<key>CFBundleExecutable</key><string>GenshinHelperMac</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>${VER#mac-v}</string>
<key>CFBundleShortVersionString</key><string>${VER#mac-v}</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSAppSleepDisabled</key><true/>
<key>NSScreenCaptureUsageDescription</key><string>Oyun penceresindeki küçük haritadan konumu bulmak için.</string>
</dict></plist>
PLIST
# Kararlı imza gereksinimi: yeniden derlemede Ekran Kaydı izni geçersiz olmasın
for B in gh-mac gh-capture; do
  codesign --force -s - -i "com.ghmac.helper.$B" -r="designated => identifier \"com.ghmac.helper.$B\"" "$APP/Contents/Resources/$B"
done
codesign --force -s - -i com.ghmac.helper -r='designated => identifier "com.ghmac.helper"' "$APP"
(cd "$DIST" && ditto -c -k --keepParent "Genshin Helper Mac.app" "GenshinHelperMac-${VER#mac-v}.zip")
rm -rf "$APP" "$WORK"

echo "== Tarayici eklentisi (degistirilmeden paketlenir)"
(cd "$ROOT" && zip -qr "$DIST/GenshinHelper-Extension-Chrome-Edge-Brave.zip" extension)
# Firefox / Zen: yukari akisin imzali .xpi dosyasi (son surumden)
XPI_URL="$(curl -fsSL https://api.github.com/repos/tuanminh26596/Genshin-helper/releases/latest | grep -o 'https://[^"]*\.xpi' | head -1 || true)"
if [ -n "$XPI_URL" ]; then curl -fsSL -o "$DIST/$(basename "$XPI_URL")" "$XPI_URL" || true; else echo "UYARI: imzali xpi bulunamadi"; fi
ls -la "$DIST"
