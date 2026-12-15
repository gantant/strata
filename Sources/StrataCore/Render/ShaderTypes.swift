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
    /// Padding to the 16-byte alignment of the C layout.
    public var pad: Float = 0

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

/// One frame of lyric words for the shader: layout box and reveal state of
/// each word in the text texture. Mirrors `struct LyricUniforms` in
/// Strata.metal (stride 272).
public struct LyricUniforms: Equatable, Sendable {
    public static let maxWords = 14
    public var rect0 = SIMD4<Float>()
    public var rect1 = SIMD4<Float>()
    public var rect2 = SIMD4<Float>()
    public var rect3 = SIMD4<Float>()
    public var rect4 = SIMD4<Float>()
    public var rect5 = SIMD4<Float>()
    public var rect6 = SIMD4<Float>()
    public var rect7 = SIMD4<Float>()
    public var rect8 = SIMD4<Float>()
    public var rect9 = SIMD4<Float>()
    public var rect10 = SIMD4<Float>()
    public var rect11 = SIMD4<Float>()
    public var rect12 = SIMD4<Float>()
    public var rect13 = SIMD4<Float>()
    public var anim0 = SIMD4<Float>()
    public var anim1 = SIMD4<Float>()
    public var anim2 = SIMD4<Float>()
    public var anim3 = SIMD4<Float>()
    public var anim4 = SIMD4<Float>()
    public var anim5 = SIMD4<Float>()
    public var anim6 = SIMD4<Float>()
    public var anim7 = SIMD4<Float>()
    public var anim8 = SIMD4<Float>()
    public var anim9 = SIMD4<Float>()
    public var anim10 = SIMD4<Float>()
    public var anim11 = SIMD4<Float>()
    public var anim12 = SIMD4<Float>()
    public var anim13 = SIMD4<Float>()
    /// Number of words to draw, 0...14.
    public var count: Int32 = 0
    /// Strength of the carved edge, 0...1.
    public var strength: Float = 1
    public var pad0: Float = 0
    public var pad1: Float = 0

    public init() {}

    /// Set one word: its box in the text texture (x0, x1, y0, y1), its reveal
    /// progress 0...1 and its opacity 0...1.
    public mutating func setWord(_ index: Int, rect: SIMD4<Float>, reveal: Float, alpha: Float) {
        guard index >= 0, index < Self.maxWords else { return }
        let anim = SIMD4<Float>(reveal, alpha, 0, 0)
        switch index {
        case 0: rect0 = rect; anim0 = anim
        case 1: rect1 = rect; anim1 = anim
        case 2: rect2 = rect; anim2 = anim
        case 3: rect3 = rect; anim3 = anim
        case 4: rect4 = rect; anim4 = anim
        case 5: rect5 = rect; anim5 = anim
        case 6: rect6 = rect; anim6 = anim
        case 7: rect7 = rect; anim7 = anim
        case 8: rect8 = rect; anim8 = anim
        case 9: rect9 = rect; anim9 = anim
        case 10: rect10 = rect; anim10 = anim
        case 11: rect11 = rect; anim11 = anim
        case 12: rect12 = rect; anim12 = anim
        default: rect13 = rect; anim13 = anim
        }
    }
}

public enum ShaderLayout {
    /// Guards the Swift/Metal struct contract at launch.
    public static var isValid: Bool {
        MemoryLayout<Uniforms>.stride == 176
            && MemoryLayout<LyricUniforms>.stride == 464
            && MemoryLayout<LyricUniforms>.offset(of: \.anim0) == 224
            && MemoryLayout<LyricUniforms>.offset(of: \.count) == 448
    }
}
