import Foundation

/// Turns the raw audio numbers into the slow values the picture uses.
///
/// All attacks and releases are in seconds, so the feel does not change with the
/// frame rate, and the mass swells and settles instead of jerking on each hit.
struct ReactionSmoother {
    private(set) var swell: Float = 0
    private(set) var glow: Float = 0
    private(set) var hue: Float = 0

    mutating func update(_ music: AudioReaction, dt: Float) -> AudioReaction {
        let step = min(max(dt, 0), 0.1)

        // Size: mostly the beat, a little of how loud this track is against its
        // own average. A small dead band hides the last of the jitter, so the
        // mass stays still while the music stays the same. Rise in ~220 ms,
        // settle over ~620 ms.
        let beat = max(0, music.beat - 0.08)
        let sizeTarget = min(1, beat * 0.95 + music.drive * 0.22)
        let rise = 1 - exp(-step / 0.22)
        let fall = 1 - exp(-step / 0.62)
        swell += (sizeTarget - swell) * (sizeTarget > swell ? rise : fall)

        // Light: follows the loudness gently.
        glow += (music.drive - glow) * (1 - exp(-step / 0.9))

        // Color: the hues turn with the track and glide to the new angle. The
        // turn stays small, so the palette keeps its own family.
        let hueTarget = (music.drive - 0.45) * 0.55
        hue += (hueTarget - hue) * (1 - exp(-step / 2.2))

        return AudioReaction(level: glow, bass: music.bass, beat: swell, hue: hue, drive: music.drive)
    }

    mutating func reset() {
        swell = 0
        glow = 0
        hue = 0
    }
}
