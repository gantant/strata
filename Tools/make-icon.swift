import AppKit
import Foundation

// Renders an Icon Composer document (`.icon`) to one square PNG, so the icon can
// become an .icns for the app bundle. The document is a folder with `icon.json`
// and the artwork under `Assets`.
//
//   swift Tools/make-icon.swift "~/Desktop/icon thing.icon" /tmp/icon-1024.png
//
// The plate follows the macOS icon grid: an 824 point square, centred in the
// 1024 canvas, with round corners.

func fail(_ message: String) -> Never {
    print(message)
    exit(1)
}

let args = CommandLine.arguments
guard args.count >= 3 else { fail("usage: make-icon <document.icon> <out.png>") }
let documentPath = (args[1] as NSString).expandingTildeInPath
let outputPath = args[2]

let size: CGFloat = 1024
let plateInset: CGFloat = 100
let cornerRadius: CGFloat = 185

guard let data = try? Data(contentsOf: URL(fileURLWithPath: documentPath + "/icon.json")),
      let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
else { fail("could not read icon.json in \(documentPath)") }

let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

/// `display-p3:0.5,0.1,0.1,1` to a colour.
func parse(_ value: String) -> CGColor? {
    let parts = value.split(separator: ":", maxSplits: 1)
    guard parts.count == 2 else { return nil }
    let numbers = parts[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard numbers.count >= 3 else { return nil }
    return CGColor(colorSpace: space,
                   components: [CGFloat(numbers[0]), CGFloat(numbers[1]), CGFloat(numbers[2]),
                                numbers.count > 3 ? CGFloat(numbers[3]) : 1])
}

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: rep)
else { fail("could not make the bitmap") }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
let ctx = context.cgContext

let plate = CGRect(x: plateInset, y: plateInset,
                   width: size - plateInset * 2, height: size - plateInset * 2)
let platePath = CGPath(roundedRect: plate, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

// The shadow the system draws under a macOS app icon.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 32, color: CGColor(gray: 0, alpha: 0.45))
ctx.addPath(platePath)
ctx.setFillColor(CGColor(gray: 0, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(platePath)
ctx.clip()

// The fill: a linear gradient from the top of the plate to the bottom.
if let fill = document["fill"] as? [String: Any],
   let stops = fill["linear-gradient"] as? [String],
   let colors = Optional(stops.compactMap { parse($0) }), colors.count >= 2 {
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray,
                              locations: colors.enumerated().map { CGFloat($0.offset) / CGFloat(colors.count - 1) })!
    ctx.drawLinearGradient(gradient,
                           start: CGPoint(x: plate.midX, y: plate.maxY),
                           end: CGPoint(x: plate.midX, y: plate.minY),
                           options: [])
} else {
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    ctx.fillPath(using: .winding)
}

// Every layer, in order, at its scale about the middle of the plate.
for group in document["groups"] as? [[String: Any]] ?? [] {
    for layer in group["layers"] as? [[String: Any]] ?? [] {
        guard let name = layer["image-name"] as? String else { continue }
        let assetPath = documentPath + "/Assets/" + name
        guard let image = NSImage(contentsOfFile: assetPath), let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { continue }

        let position = layer["position"] as? [String: Any] ?? [:]
        let scale = CGFloat(position["scale"] as? Double ?? 1)
        let translation = position["translation-in-points"] as? [Double] ?? [0, 0]
        let offset = CGPoint(x: CGFloat(translation.count > 0 ? translation[0] : 0),
                             y: CGFloat(translation.count > 1 ? translation[1] : 0))

        let width = CGFloat(cgImage.width) * scale
        let height = CGFloat(cgImage.height) * scale
        let frame = CGRect(x: plate.midX - width / 2 + offset.x,
                           y: plate.midY - height / 2 - offset.y,
                           width: width, height: height)
        ctx.draw(cgImage, in: frame)
    }
}

// A faint inner edge, as macOS gives its own icons.
ctx.addPath(platePath)
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.10))
ctx.setLineWidth(3)
ctx.strokePath()

ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { fail("could not encode the PNG") }
try! png.write(to: URL(fileURLWithPath: outputPath))
print("wrote \(outputPath)")
