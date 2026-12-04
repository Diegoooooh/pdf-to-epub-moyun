#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$SCRIPT_DIR/Sources"
OUT_DIR="${1:-$SCRIPT_DIR/build}"
APP_NAME="墨韵EPUB"
APP_BUNDLE="$OUT_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Cleaning previous bundle..."
mkdir -p "$OUT_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "==> Compiling Swift sources for macOS (arm64)..."
swiftc \
  -target arm64-apple-macosx14.0 \
  -swift-version 5 \
  -parse-as-library \
  -O \
  -framework SwiftUI \
  -framework AppKit \
  -framework PDFKit \
  -framework Vision \
  -framework WebKit \
  -framework CoreGraphics \
  -framework UniformTypeIdentifiers \
  "$SRC_DIR/Models.swift" \
  "$SRC_DIR/ScriptConverter.swift" \
  "$SRC_DIR/ClutterCleaner.swift" \
  "$SRC_DIR/TextFidelityEngine.swift" \
  "$SRC_DIR/FootnoteEngine.swift" \
  "$SRC_DIR/LocalFontClassifier.swift" \
  "$SRC_DIR/HistoryStore.swift" \
  "$SRC_DIR/AICheckpointStore.swift" \
  "$SRC_DIR/AITelemetry.swift" \
  "$SRC_DIR/GeminiAIService.swift" \
  "$SRC_DIR/PaddleOCRService.swift" \
  "$SRC_DIR/AIVisionAndSyncPipeline.swift" \
  "$SRC_DIR/AIWorkbenchChatService.swift" \
  "$SRC_DIR/EPUBImporter.swift" \
  "$SRC_DIR/PDFExtractionEngine.swift" \
  "$SRC_DIR/FontEmbedManager.swift" \
  "$SRC_DIR/EPUBRenderer.swift" \
  "$SRC_DIR/EPUBExporter.swift" \
  "$SRC_DIR/EPUBFontRepairEngine.swift" \
  "$SRC_DIR/AppViewModel.swift" \
  "$SRC_DIR/LeftSidebarView.swift" \
  "$SRC_DIR/CenterEditorView.swift" \
  "$SRC_DIR/RightKindlePreviewView.swift" \
  "$SRC_DIR/SettingsSheetView.swift" \
  "$SRC_DIR/ClutterCleanupSheetView.swift" \
  "$SRC_DIR/GeminiSettingsSheetView.swift" \
  "$SRC_DIR/QualityCheckSheetView.swift" \
  "$SRC_DIR/GlobalFindReplaceSheetView.swift" \
  "$SRC_DIR/WelcomeLibraryView.swift" \
  "$SRC_DIR/MainWorkbenchView.swift" \
  "$SRC_DIR/MoYunEPUBApp.swift" \
  -o "$MACOS_DIR/MoYunEPUB"

echo "==> Generating native AppIcon.icns..."
swift - "$RESOURCES_DIR/AppIcon.icns" <<'SWIFT_ICON'
import AppKit
import CoreGraphics
import Foundation

let _ = NSApplication.shared
let outPath = CommandLine.arguments[1]

func drawIconPNG(px: Int) -> Data? {
    let s = CGFloat(px)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    let rect = NSRect(x: 0, y: 0, width: s, height: s)
    let pad = s * 0.08
    let cardRect = rect.insetBy(dx: pad, dy: pad)
    let corner = s * 0.20

    let path = NSBezierPath(roundedRect: cardRect, xRadius: corner, yRadius: corner)
    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.11, green: 0.27, blue: 0.30, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.06, green: 0.15, blue: 0.19, alpha: 1.0)
    )!
    grad.draw(in: path, angle: -60)

    let pageRect = cardRect.insetBy(dx: s * 0.14, dy: s * 0.12)
    let pagePath = NSBezierPath(roundedRect: pageRect, xRadius: s * 0.05, yRadius: s * 0.05)
    NSColor(calibratedRed: 0.96, green: 0.94, blue: 0.89, alpha: 0.96).setFill()
    pagePath.fill()

    NSColor(calibratedRed: 0.72, green: 0.25, blue: 0.20, alpha: 0.85).setFill()
    NSRect(x: pageRect.minX + s * 0.05, y: pageRect.minY + s * 0.06, width: max(1, s * 0.015), height: pageRect.height - s * 0.12).fill()

    let font = NSFont(name: "Songti SC", size: s * 0.38) ?? NSFont.systemFont(ofSize: s * 0.38, weight: .bold)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.15, alpha: 1.0)
    ]
    let str = NSAttributedString(string: "墨", attributes: attrs)
    let strSize = str.size()
    let drawPoint = NSPoint(
        x: pageRect.midX - strSize.width / 2 + s * 0.02,
        y: pageRect.midY - strSize.height / 2 + s * 0.02
    )
    str.draw(at: drawPoint)

    let sealSize = s * 0.14
    let sealRect = NSRect(x: pageRect.maxX - sealSize - s * 0.05, y: pageRect.minY + s * 0.05, width: sealSize, height: sealSize)
    let sealPath = NSBezierPath(roundedRect: sealRect, xRadius: s * 0.02, yRadius: s * 0.02)
    NSColor(calibratedRed: 0.75, green: 0.21, blue: 0.18, alpha: 0.92).setFill()
    sealPath.fill()

    NSGraphicsContext.restoreGraphicsState()
    guard let cgImg = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImg)
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ data: inout Data, _ val: UInt32) {
    var be = val.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

let chunks: [(String, Int)] = [("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024)]
var body = Data()
for (fourCC, px) in chunks {
    guard let png = drawIconPNG(px: px) else { exit(1) }
    body.append(contentsOf: fourCC.utf8)
    appendUInt32BE(&body, UInt32(8 + png.count))
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
appendUInt32BE(&icns, UInt32(8 + body.count))
icns.append(body)

try icns.write(to: URL(fileURLWithPath: outPath))
SWIFT_ICON

echo "==> Writing Info.plist..."
cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>墨韵EPUB</string>
    <key>CFBundleExecutable</key>
    <string>MoYunEPUB</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.moyun.epubworkbench</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>墨韵EPUB</string>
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
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>pdf</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>PDF Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
        </dict>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>epub</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>EPUB E-Book</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "==> Bundling open-source fonts & subsetter libs..."
if [ -d "$SCRIPT_DIR/Resources/Fonts" ]; then
  cp -R "$SCRIPT_DIR/Resources/Fonts" "$RESOURCES_DIR/Fonts"
fi
if [ -d "$SCRIPT_DIR/Resources/PyLibs" ]; then
  cp -R "$SCRIPT_DIR/Resources/PyLibs" "$RESOURCES_DIR/PyLibs"
fi

echo "==> Ad-hoc code signing..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Build succeeded: $APP_BUNDLE"
