#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="MacResourceGuard"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
INSTALL_DIR="$HOME/Applications"
INSTALL_APP="$INSTALL_DIR/$APP_NAME.app"

rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "[1/4] Compiling native arm64 Swift binary..."
swiftc -O \
    -swift-version 5 \
    -target arm64-apple-macosx13.0 \
    -framework AppKit \
    -framework Foundation \
    "$ROOT_DIR/Sources/Models.swift" \
    "$ROOT_DIR/Sources/SystemMonitor.swift" \
    "$ROOT_DIR/Sources/AlertEngine.swift" \
    "$ROOT_DIR/Sources/ProcessActionManager.swift" \
    "$ROOT_DIR/Sources/AlertPanel.swift" \
    "$ROOT_DIR/Sources/PreferencesWindow.swift" \
    "$ROOT_DIR/Sources/AppDelegate.swift" \
    "$ROOT_DIR/Sources/main.swift" \
    -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "[2/4] Copying Info.plist and generating AppIcon.icns..."
cp "$ROOT_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: px, height: px)
    let inset = CGFloat(px) * 0.08
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let path = NSBezierPath(roundedRect: bgRect, xRadius: CGFloat(px) * 0.22, yRadius: CGFloat(px) * 0.22)

    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.14, green: 0.45, blue: 0.88, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.08, green: 0.21, blue: 0.50, alpha: 1.0)
    )!
    grad.draw(in: path, angle: -90)

    if let sym = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: CGFloat(px) * 0.46, weight: .semibold)
        if let styled = sym.withSymbolConfiguration(cfg) {
            let tinted = NSImage(size: styled.size)
            tinted.lockFocus()
            NSColor.white.set()
            let r = NSRect(origin: .zero, size: styled.size)
            styled.draw(in: r)
            r.fill(using: .sourceAtop)
            tinted.unlockFocus()

            let drawW = CGFloat(px) * 0.58
            let aspect = styled.size.height / max(styled.size.width, 1)
            let drawH = drawW * aspect
            let drawRect = NSRect(
                x: (CGFloat(px) - drawW) / 2.0,
                y: (CGFloat(px) - drawH) / 2.0,
                width: drawW,
                height: drawH
            )
            tinted.draw(in: drawRect)
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "[3/4] Ad-hoc signing $APP_NAME.app..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "[4/4] Installing to $INSTALL_APP..."
mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALL_APP"
cp -R "$APP_BUNDLE" "$INSTALL_APP"

echo "Done: $INSTALL_APP"
