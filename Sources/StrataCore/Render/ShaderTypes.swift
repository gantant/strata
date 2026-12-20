import Foundation
import simd

/// The fixed parts of the Bloom look. Two presets: the close view, where one
/// large mass sits in the middle of the frame, and the wide view, where the
/// color mesh fills it.
public struct Look: Sendable {
    public let zoom: Float
    public let detail: Float
    public let glow: Float
    public let grain: Float
    public let vignette: Float
    /// Speed of the artwork. The palette loop uses wall-clock time instead.
    public let speed: Float

    public static let focused = Look(zoom: 2.2, detail: 0.49, glow: 0.47,
                                     grain: 0.26, vignette: 0.41, speed: 3)

    public static let wide = Look(zoom: 1.0, detail: 0.52, glow: 0.38,
                                  grain: 0.20, vignette: 0.34, speed: 3)
}

/// Layout-identical mirror of `struct Uniforms` in Strata.metal (stride 176).
public struct Uniforms: Equatable, Sendable {
    public var resolution: SIMD2<Float> = .init(1, 1)
    public var time: Float = 0
    public var aspect: Float = 1
    public var zoom: Float = 2.2
    public var grain: Float = 0.26
    public var vignette: Float = 0.41
    public var detail: Float = 0.49
    public var glow: Float = 0.47
    /// Mini-LED mode: always on. Dark tones crush to true black so the panel can
    /// switch those pixels off.
    public var deepBlack: Float = 1
    public var colorCount: Int32 = 5
    /// 1 when the colors are a set of separate colors from album art, so each
    /// node of the mass takes one whole color. 0 for a palette ramp, where each
    /// node takes a tone inside the ramp.
    public var nodeMode: Int32 = 0
    /// Music reaction, 0...1. Zero when the toggle is off or nothing plays.
    public var reactBass: Float = 0
    public var reactLevel: Float = 0
    /// Smoothed beat swell, 0...1.
    public var reactBeat: Float = 0
    /// Hue turn in radians, driven by the brightness of the music.
    public var reactHue: Float = 0
    /// Spectrum bands 0 to 3, low to high, 0...1.
    public var bandsLo: SIMD4<Float> = .zero
    /// Spectrum bands 4 to 7, low to high, 0...1.
    public var bandsHi: SIMD4<Float> = .zero
    /// Loudness history for the waveform ring, oldest first, 0...1.
    public var wave0: SIMD4<Float> = .zero
    public var wave1: SIMD4<Float> = .zero
    public var wave2: SIMD4<Float> = .zero
    public var wave3: SIMD4<Float> = .zero
    /// Low mids: node spread, 0...1.
    public var reactSpread: Float = 0
    /// High mids: edge sharpness, 0...1.
    public var reactSharp: Float = 0
    /// Treble: glow, 0...1.
    public var reactTreble: Float = 0
    /// Visibility of the picture: 1 is full, 0 fades the blob into black.
    public var veil: Float = 1

    public init() {}

    public init(time: Float, colorCount: Int, look: Look, nodeMode: Bool = false) {
        self.time = time
        self.nodeMode = nodeMode ? 1 : 0
        zoom = look.zoom
        grain = look.grain
        vignette = look.vignette
        detail = look.detail
        glow = look.glow
        deepBlack = 1
        self.colorCount = Int32(max(colorCount, 2))
    }
}

public enum ShaderLayout {
    /// Guards the Swift/Metal struct contract at launch.
    public static var isValid: Bool {
        MemoryLayout<Uniforms>.stride == 176
    }
}
