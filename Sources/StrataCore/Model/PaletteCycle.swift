import Foundation
import simd

/// Slow rotation through the palette list for a moving wallpaper.
///
/// Each step holds the current palette, then crossfades into the next one, so
/// the colour changes never cut. All players (studio preview, ambient window,
/// live desktop and the screen saver) read their colours from here, so they
/// stay in step with the same settings.
public enum PaletteCycle {
    /// Share of each step spent fading. The rest holds the palette.
    private static let fadePortion: Float = 0.55

    /// Colours at `time` seconds, starting from `baseIndex`.
    /// With `looping` off this is just the base palette.
    public static func colors(baseIndex: Int,
                              looping: Bool,
                              seconds: Double,
                              time: Float) -> [SIMD4<Float>] {
        let count = Palette.all.count
        guard looping, count > 1 else { return Palette.at(baseIndex).colors }

        let step = Float(max(seconds, 5))
        let position = max(time, 0) / step
        let index = Int(position.rounded(.down))
        let phase = position - Float(index)

        let current = Palette.at((baseIndex + index) % count).colors
        guard phase > 1 - fadePortion else { return current }
        let next = Palette.at((baseIndex + index + 1) % count).colors
        guard current.count == next.count else { return current }

        let t = smooth((phase - (1 - fadePortion)) / fadePortion)
        return zip(current, next).map { from, to in
            SIMD4(from.x + (to.x - from.x) * t,
                  from.y + (to.y - from.y) * t,
                  from.z + (to.z - from.z) * t,
                  1)
        }
    }

    public static func colors(recipe: Recipe, time: Float) -> [SIMD4<Float>] {
        colors(baseIndex: recipe.paletteIndex,
               looping: recipe.paletteLoop,
               seconds: recipe.paletteLoopSeconds,
               time: time)
    }

    private static func smooth(_ t: Float) -> Float {
        let clamped = min(max(t, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }
}
