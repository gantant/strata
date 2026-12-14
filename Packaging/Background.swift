// Draws the backdrop for the Strata disk image: the wallpaper's own colors, a
// soft arrow between the two icons, and two lines of text. Run it to make
// Packaging/dmg-background.tiff, the image Finder shows in the disk image
// window. The window is 600 x 400 points, so the picture is 1200 x 800 pixels.
//
//   swiftc -O Packaging/Background.swift -o /tmp/strata-bg && /tmp/strata-bg

import AppKit
import CoreImage

let scale: CGFloat = 2
let width: CGFloat = 600 * scale
let height: CGFloat = 400 * scale

let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

func color(_ hex: String, _ alpha: CGFloat) -> CGColor {
    var value = hex
    if value.hasPrefix("#") { value.removeFirst() }
    guard let number = UInt32(value, radix: 16) else { return CGColor(gray: 0, alpha: alpha) }
    let red = CGFloat((number >> 16) & 0xFF) / 255
    let green = CGFloat((number >> 8) & 0xFF) / 255
    let blue = CGFloat(number & 0xFF) / 255
    return CGColor(colorSpace: space, components: [red, green, blue, alpha])!
}

/// A point in the 600 x 400 window, in pixels, with the origin at the top left
/// like Finder uses.
func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: x * scale, y: height - y * scale)
}

func makeContext() -> CGContext {
    CGContext(data: nil, width: Int(width), height: Int(height),
              bitsPerComponent: 8, bytesPerRow: 0, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func blob(_ ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
    let clear = color.copy(alpha: 0)!
    let gradient = CGGradient(colorsSpace: space, colors: [color, clear] as CFArray,
                              locations: [0, 1])!
    ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                           endCenter: center, endRadius: radius, options: [])
}

// MARK: - The mesh, blurred until it is only light

let base = makeContext()

let cool = color("#0A0710", 1)
let warm = color("#170A0B", 1)
let background = CGGradient(colorsSpace: space, colors: [cool, warm] as CFArray,
                            locations: [0, 1])!
base.drawLinearGradient(background,
                        start: CGPoint(x: 0, y: height),
                        end: CGPoint(x: 0, y: 0), options: [])

blob(base, center: at(120, 330), radius: 380, color: color("#4B1B5E", 0.55))
blob(base, center: at(470, 250), radius: 420, color: color("#B93A63", 0.50))
blob(base, center: at(330, 430), radius: 340, color: color("#D8402E", 0.42))
blob(base, center: at(300, 190), radius: 300, color: color("#F0834F", 0.30))
blob(base, center: at(190, 120), radius: 220, color: color("#FFD8A6", 0.16))

let mesh = base.makeImage()!
let ci = CIImage(cgImage: mesh)
let soft = ci.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 80])
    .cropped(to: ci.extent)
let ciContext = CIContext(options: [.workingColorSpace: space])
let softImage = ciContext.createCGImage(soft, from: ci.extent)!

// MARK: - Arrow and words on top

let ctx = makeContext()
ctx.draw(softImage, in: CGRect(x: 0, y: 0, width: width, height: height))



// A slot for each icon: a translucent rounded rectangle, over the icon and the
// name that Finder draws under it.
for centerX in [160.0, 440.0] as [CGFloat] {
    let plate = CGRect(x: (centerX - 62) * scale, y: height - 320 * scale,
                       width: 124 * scale, height: 176 * scale)
    let path = CGPath(roundedRect: plate, cornerWidth: 20 * scale,
                      cornerHeight: 20 * scale, transform: nil)
    ctx.addPath(path)
    ctx.setFillColor(color("#FFFFFF", 0.30))
    ctx.fillPath()
    ctx.addPath(path)
    ctx.setStrokeColor(color("#FFFFFF", 0.46))
    ctx.setLineWidth(1 * scale)
    ctx.strokePath()
}

// A thin line and a chevron, from the app towards the Applications folder.
let from = at(232, 210)
let to = at(368, 210)
let arrow = CGMutablePath()
arrow.move(to: from)
arrow.addLine(to: to)
arrow.move(to: at(352, 194))
arrow.addLine(to: to)
arrow.addLine(to: at(352, 226))

// A soft glow first, then the line itself, so the arrow reads on the mesh.
ctx.addPath(arrow)
ctx.setStrokeColor(color("#FFFFFF", 0.07))
ctx.setLineWidth(14)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.strokePath()

ctx.addPath(arrow)
ctx.setStrokeColor(color("#FFFFFF", 0.46))
ctx.setLineWidth(1.7 * scale)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.strokePath()

let paragraph = NSMutableParagraphStyle()
paragraph.alignment = .center

let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = graphics

func write(_ text: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat,
           centerY: CGFloat) {
    // White text, with a dark shadow under it, so it stays clear on the mesh
    // without a plate behind it.
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.85)
    shadow.shadowBlurRadius = 9 * scale
    shadow.shadowOffset = .zero
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size * scale, weight: weight),
        .foregroundColor: NSColor(white: 1, alpha: alpha),
        .paragraphStyle: paragraph,
        .kern: 0.2 * scale,
        .shadow: shadow,
    ]
    let box = NSRect(x: 0, y: height - centerY * scale - 20 * scale,
                     width: width, height: 40 * scale)
    (text as NSString).draw(in: box, withAttributes: attributes)
}

write("Drag Strata to Applications", size: 15, weight: .semibold, alpha: 1.0, centerY: 92)

let picture = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: picture)
let png = rep.representation(using: .png, properties: [:])!
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1
              ? CommandLine.arguments[1] : "/tmp/dmg-background@2x.png")
try png.write(to: out)
print("wrote \(out.path) at \(Int(width))x\(Int(height))")
