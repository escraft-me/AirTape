#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
version=$(cat VERSION)
bundle=${AIRTAPE_BUNDLE_ID:-me.escraft.airtape}
[[ $bundle =~ ^[a-zA-Z0-9.-]+$ && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
mkdir -p deliverables/AirTape-build/{tmp,home,cache}
export TMPDIR="$root/deliverables/AirTape-build/tmp" CFFIXED_USER_HOME="$root/deliverables/AirTape-build/home" CLANG_MODULE_CACHE_PATH="$root/deliverables/AirTape-build/cache" SWIFTPM_MODULECACHE_OVERRIDE="$root/deliverables/AirTape-build/cache"
swift build -c release --disable-sandbox --cache-path "$TMPDIR/spm" --config-path "$TMPDIR/config" --security-path "$TMPDIR/security"
app="$root/deliverables/AirTape.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
bin=$(swift build -c release --show-bin-path --disable-sandbox --cache-path "$TMPDIR/spm" --config-path "$TMPDIR/config" --security-path "$TMPDIR/security")
cp "$bin/AirTape" "$app/Contents/MacOS/AirTape"
resources="$app/Contents/Resources"
mkdir -p "$resources"
icons=$(mktemp -d "$TMPDIR/icons.XXXXXX")
trap 'rm -rf "$icons"' EXIT
mkdir "$icons/AppIcon.iconset"
cat > "$icons/icon.swift" <<'SWIFT'
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = size * scale
    let side = CGFloat(pixels)
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let tile = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side / 10, dy: side / 10)
    let shape = CGPath(roundedRect: tile, cornerWidth: side * 0.18, cornerHeight: side * 0.18, transform: nil)
    context.saveGState()
    context.addPath(shape)
    context.clip()
    let blue = CGGradient(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
      colorComponents: [0.12,0.65,1,1, 0.02,0.30,0.92,1, 0.02,0.07,0.46,1],
      locations: [0,0.52,1], count: 3)!
    context.drawLinearGradient(blue, start: CGPoint(x: side/2, y: tile.maxY),
      end: CGPoint(x: side/2, y: tile.minY), options: [])
    let glow = CGGradient(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
      colorComponents: [0.6,1,1,0.45, 0.2,0.7,1,0], locations: [0,1], count: 2)!
    let center = CGPoint(x: side * 0.32, y: tile.maxY)
    context.drawRadialGradient(glow, startCenter: center, startRadius: 0,
      endCenter: center, endRadius: side * 0.55, options: [])
    context.setStrokeColor(gray: 1, alpha: 0.46)
    context.setLineWidth(max(1, side * 0.017))
    context.addPath(shape)
    context.strokePath()
    context.restoreGState()
    context.setShadow(offset: CGSize(width: 0, height: -side * 0.018),
      blur: side * 0.027, color: CGColor(gray: 0, alpha: 0.35))
    context.setFillColor(gray: 1, alpha: 1)
    let width = max(1, (side * 0.064).rounded())
    for (index, fraction) in [0.16, 0.36, 0.56, 0.36, 0.16].enumerated() {
      let height = (side * fraction / 2).rounded() * 2
      let x = (side / 2 + CGFloat(index - 2) * side * 0.12 - width / 2).rounded()
      let bar = CGRect(x: x, y: (side - height) / 2, width: width, height: height)
      context.addPath(CGPath(roundedRect: bar, cornerWidth: width / 2,
                             cornerHeight: width / 2, transform: nil))
      context.fillPath()
    }
    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    let suffix = scale == 1 ? "" : "@2x"
    let file = folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
    try bitmap.representation(using: .png, properties: [:])!.write(to: file)
  }
}
SWIFT
swift -swift-version 6 "$icons/icon.swift" "$icons/AppIcon.iconset"
iconutil -c icns "$icons/AppIcon.iconset" -o "$icons/AppIcon.icns"
cp "$icons/AppIcon.icns" "$resources/"
cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleName</key><string>AirTape</string>
<key>CFBundleExecutable</key><string>AirTape</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.2</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
<key>NSAudioCaptureUsageDescription</key><string>Record system audio or audio from selected apps during meetings.</string>
<key>NSMicrophoneUsageDescription</key><string>Include your voice in recordings.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
mkdir -p "$resources/"{en,zh-Hans}.lproj
cat >"$resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"NSAudioCaptureUsageDescription" = "Record system audio or audio from selected apps during meetings.";
"NSMicrophoneUsageDescription" = "Include your voice in recordings.";
STRINGS
cat >"$resources/zh-Hans.lproj/InfoPlist.strings" <<'STRINGS'
"NSAudioCaptureUsageDescription" = "录制会议中系统或所选应用播放的声音。";
"NSMicrophoneUsageDescription" = "在录音中加入你的声音。";
STRINGS
plutil -lint "$app/Contents/Info.plist" "$resources/en.lproj/InfoPlist.strings" "$resources/zh-Hans.lproj/InfoPlist.strings"
sign=(--force --sign "${DEVELOPER_ID:--}")
if [[ ${DEVELOPER_ID:--} != - ]]; then
  cat >"$icons/entitlements.plist" <<'ENTITLEMENTS'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.device.audio-input</key><true/>
</dict></plist>
ENTITLEMENTS
  sign+=(--options runtime --timestamp --entitlements "$icons/entitlements.plist")
fi
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
