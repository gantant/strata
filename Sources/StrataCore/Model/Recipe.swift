import Foundation

/// The only settings the app keeps: which palette to start on, and whether the
/// colour loop runs.
public struct Recipe: Codable, Equatable, Sendable {
    public var paletteIndex: Int = 0
    public var paletteLoop: Bool = true
    public var paletteLoopSeconds: Double = 45
    /// True shows the close view: one large mass in the middle of the frame.
    public var bloomFocus: Bool = true
    /// True makes the artwork react to the system audio.
    public var audioReactive: Bool = false
    /// True lets the colours of the playing album art take over. False keeps the
    /// chosen palette while the music still moves the picture.
    public var useArtworkColors: Bool = true

    public init() {}

    /// Decodes leniently so a recipe saved by an earlier build still loads.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = Recipe()
        paletteIndex = try container.decodeIfPresent(Int.self, forKey: .paletteIndex) ?? fallback.paletteIndex
        paletteLoop = try container.decodeIfPresent(Bool.self, forKey: .paletteLoop) ?? fallback.paletteLoop
        paletteLoopSeconds = try container.decodeIfPresent(Double.self, forKey: .paletteLoopSeconds) ?? fallback.paletteLoopSeconds
        bloomFocus = try container.decodeIfPresent(Bool.self, forKey: .bloomFocus) ?? fallback.bloomFocus
        audioReactive = try container.decodeIfPresent(Bool.self, forKey: .audioReactive) ?? fallback.audioReactive
        useArtworkColors = try container.decodeIfPresent(Bool.self, forKey: .useArtworkColors) ?? fallback.useArtworkColors
    }

    public var palette: Palette { Palette.at(paletteIndex) }
}
