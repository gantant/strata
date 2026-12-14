import CoreGraphics
import Foundation
import simd

/// A curated five-stop colour ramp. Stored as display sRGB, converted to
/// linear light for the renderer so gradients and glows mix correctly.
public struct Palette: Identifiable, Hashable, Sendable {
    public let id: Int
    public let name: String
    /// Display-space sRGB, 0...1.
    public let sRGB: [SIMD3<Float>]

    public init(id: Int, name: String, hex: [String]) {
        self.id = id
        self.name = name
        self.sRGB = hex.map { Palette.parse($0) }
    }

    /// Linear-light RGBA tuples consumed by the shader.
    public var colors: [SIMD4<Float>] {
        sRGB.map { c in
            SIMD4(Palette.toLinear(c.x), Palette.toLinear(c.y), Palette.toLinear(c.z), 1)
        }
    }

    public var cgColors: [CGColor] {
        sRGB.map { c in
            CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        }
    }

    public static let all: [Palette] = [
        Palette(id: 0, name: "Ember", hex: ["#150A24", "#4B1B5E", "#B93A63", "#F0834F", "#FFD8A6"]),
        Palette(id: 1, name: "Glacier", hex: ["#050F1C", "#0D3448", "#2A7A8C", "#8FD3CE", "#EAF7F4"]),
        Palette(id: 2, name: "Sage", hex: ["#0E211A", "#234C38", "#5B8A66", "#B6C9A5", "#F3F0E3"]),
        Palette(id: 3, name: "Noir", hex: ["#050508", "#171A22", "#39404F", "#8B94A9", "#E9EDF6"]),
        Palette(id: 4, name: "Ultraviolet", hex: ["#0A0325", "#280E66", "#6A2FB5", "#C56BE0", "#FFC6E9"]),
        Palette(id: 5, name: "Clay", hex: ["#1A0E0A", "#45220F", "#9A4726", "#DE8F55", "#F7DBBA"]),
        // True-black first stops: the panel can switch those pixels off entirely.
        Palette(id: 6, name: "Obsidian", hex: ["#000000", "#07070A", "#26282F", "#8A90A0", "#F4F7FF"]),
        Palette(id: 7, name: "Neon", hex: ["#000000", "#0B0518", "#FF2D95", "#00E5FF", "#FFF6B0"]),
        Palette(id: 8, name: "Verdant", hex: ["#000000", "#06231A", "#1C7A55", "#6FE3A6", "#EAFFF3"]),
        Palette(id: 9, name: "Solar", hex: ["#080300", "#4A1500", "#D94F1E", "#FFA53D", "#FFF1C4"]),
        Palette(id: 10, name: "Rose", hex: ["#08030A", "#3A0A2A", "#B02462", "#F07AA8", "#FFE3EE"]),
        Palette(id: 11, name: "Deep Ice", hex: ["#000000", "#061320", "#123B5E", "#5FA8D3", "#E6F6FF"]),
    ]

    public static func at(_ index: Int) -> Palette {
        all[min(max(index, 0), all.count - 1)]
    }

    // MARK: - Colour space

    public static func toLinear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    public static func toSRGB(_ c: Float) -> Float {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    private static func parse(_ hex: String) -> SIMD3<Float> {
        var value = hex
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let int = UInt32(value, radix: 16) else { return .zero }
        return SIMD3(
            Float((int >> 16) & 0xFF) / 255,
            Float((int >> 8) & 0xFF) / 255,
            Float(int & 0xFF) / 255
        )
    }
}
