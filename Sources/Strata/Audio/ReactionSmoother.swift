import Foundation
import simd
import StrataCore

/// What the shader sees each frame.
struct VisualReaction {
    /// Low band loudness, 0...1.
    var bass: Float = 0
    /// Overall loudness, 0...1.
    var level: Float = 0
    /// Size swell, 0...1.
    var beat: Float = 0
    /// Short flash on a hit, 0...1. It starts at once and fades in about 100 ms.
    var pulse: Float = 0
    /// Hue turn in radians, from how bright the sound is.
    var hue: Float = 0
    /// Low mids: node spread, 0...1.
    var spread: Float = 0
    /// High mids: edge sharpness, 0...1.
    var sharp: Float = 0
    /// Treble: glow, 0...1.
    var treble: Float = 0
    /// The eight spectrum bands, low to high, 0...1.
    var bands = SIMD8<Float>()
    /// Loudness history for the waveform ring, oldest first, 0...1.
    var wave = [Float](repeating: 0, count: ReactionSmoother.waveCount)
}

/// Turns the raw audio numbers into the slow values the picture uses.
///
/// All attacks and releases are in seconds, so the feel does not change with the
/// frame rate. Hits come from the music and from a tempo clock: the clock starts
/// a hit slightly early, because the eye is slower than the ear.
struct ReactionSmoother {
    static let waveCount = 16

    private(set) var swell: Float = 0
    private(set) var glow: Float = 0
    private(set) var hue: Float = 0
    private(set) var pulse: Float = 0
    private var spread: Float = 0
    private var sharp: Float = 0
    private var treble: Float = 0
    private var bands = SIMD8<Float>()
    private var wave = [Float](repeating: 0, count: waveCount)
    private var waveClock: Float = 0
    /// Seconds since the last beat of the tempo clock.
    private var beatClock: Float = 0
    /// Seconds since the last flash.
    private var sincePulse: Float = 10
    private var wasHit = false

    mutating func update(_ music: AudioReaction, dt: Float) -> VisualReaction {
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

        // Color: the hue turns with the brightness of the sound, not its volume.
        let hueTarget = (music.centroid - 0.5) * 1.3
        hue += (hueTarget - hue) * (1 - exp(-step / 2.2))

        // The bands push the shape: low mids spread the nodes, high mids sharpen
        // the edges, treble lifts the glow.
        let follow = 1 - exp(-step / 0.14)
        bands += (music.bands - bands) * follow
        spread += ((bands[2] + bands[3]) * 0.5 - spread) * follow
        sharp += ((bands[4] + bands[5]) * 0.5 - sharp) * follow
        treble += ((bands[6] + bands[7]) * 0.5 - treble) * follow

        // The hit flash: a real hit starts it, and the tempo clock keeps it
        // going between hits. The clock starts the flash about 45 ms before the
        // beat, so it lands on the beat when the eye sees it.
        sincePulse += step
        pulse *= exp(-step / 0.10)
        let tempoOn = music.confidence > 0.35 && music.period > 0.22 && music.period < 1.6
        let hit = music.beat > 0.12
        let hitNow = hit && !wasHit
        wasHit = hit
        var fire = false
        if tempoOn {
            let lead: Float = 0.045
            let before = beatClock
            beatClock += step
            if before < music.period - lead, beatClock >= music.period - lead {
                fire = true
            }
            if beatClock >= music.period {
                beatClock -= music.period
            }
        } else {
            beatClock = 0
        }
        if hitNow {
            // Every real hit sets the start of the beat clock, so the next flash
            // lands on the next beat. The hit itself starts a flash only when
            // enough time has passed: one flash per beat.
            let minGap: Float = tempoOn ? max(0.20, 0.62 * music.period) : 0.28
            beatClock = 0
            if sincePulse > minGap { fire = true }
        }
        if fire {
            pulse = min(1, pulse + 0.85)
            sincePulse = 0
        }

        // The waveform: one value every 1/12 s, so the ring holds the last 1.3 s.
        // It follows the bands and the swell, not the overall volume, so it
        // moves with the drums instead of sitting at one value.
        waveClock += step
        let interval: Float = 1.0 / 12.0
        let meanBand = (bands[0] + bands[1] + bands[2] + bands[3]
                        + bands[4] + bands[5] + bands[6] + bands[7]) / 8
        let sample = min(1, max(0, 0.16 + 0.45 * meanBand + 0.62 * swell))
        while waveClock >= interval {
            waveClock -= interval
            wave.removeFirst()
            wave.append(sample)
        }

        return VisualReaction(
            bass: music.bass,
            level: glow,
            beat: swell,
            pulse: pulse,
            hue: hue,
            spread: min(1, spread),
            sharp: min(1, sharp),
            treble: min(1, treble),
            bands: bands,
            wave: wave
        )
    }

    mutating func reset() {
        swell = 0
        glow = 0
        hue = 0
        pulse = 0
        spread = 0
        sharp = 0
        treble = 0
        bands = .zero
        wave = [Float](repeating: 0, count: Self.waveCount)
        waveClock = 0
        beatClock = 0
        sincePulse = 10
        wasHit = false
    }
}

extension Uniforms {
    /// Copy one frame of a reaction into the shader values.
    mutating func apply(_ reaction: VisualReaction) {
        reactBass = reaction.bass
        reactLevel = reaction.level
        reactBeat = reaction.beat
        reactHue = reaction.hue
        reactPulse = reaction.pulse
        reactSpread = reaction.spread
        reactSharp = reaction.sharp
        reactTreble = reaction.treble
        bandsLo = SIMD4(reaction.bands[0], reaction.bands[1], reaction.bands[2], reaction.bands[3])
        bandsHi = SIMD4(reaction.bands[4], reaction.bands[5], reaction.bands[6], reaction.bands[7])
        let w = reaction.wave.count == ReactionSmoother.waveCount
            ? reaction.wave
            : [Float](repeating: 0, count: ReactionSmoother.waveCount)
        wave0 = SIMD4(w[0], w[1], w[2], w[3])
        wave1 = SIMD4(w[4], w[5], w[6], w[7])
        wave2 = SIMD4(w[8], w[9], w[10], w[11])
        wave3 = SIMD4(w[12], w[13], w[14], w[15])
    }
}
