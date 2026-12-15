import Foundation

/// Finds the tempo of the music from the times of its hits.
///
/// Hits that keep a steady distance set the beat period. Hits that do not fit
/// count as noise, and the tempo is forgotten when the music stops.
struct BeatTracker {
    /// Seconds per beat. Zero while the tempo is unknown.
    private(set) var period: Float = 0
    /// 0...1. High while the hits fall on the beat.
    private(set) var confidence: Float = 0
    private var lastHit: Float = -10
    /// Seconds since the last hit. The tempo rests for a moment after each hit,
    /// and is forgotten only when the hits stop for good.
    private var sinceHit: Float = 100

    /// A hit at `time` seconds, counted from the start of the audio.
    mutating func hit(at time: Float) {
        let interval = time - lastHit
        lastHit = time
        sinceHit = 0
        guard interval > 0.12, interval < 2.5 else { return }
        guard period > 0, confidence >= 0.15 else {
            period = Self.fold(interval)
            confidence = max(confidence, 0.2)
            return
        }
        let steady = abs(interval - period) < 0.09 * period
        let twice = abs(interval - 2 * period) < 0.09 * (2 * period)
        let half = abs(interval - period / 2) < 0.09 * (period / 2)
        if steady {
            period = period * 0.88 + interval * 0.12
            confidence = min(1, confidence + 0.22)
        } else if twice {
            confidence = min(1, confidence + 0.08)
        } else if half {
            // A hit on the off-beat, like a hi-hat between two beats. It says
            // nothing new about the tempo, so the period stays where it is.
            confidence = min(1, confidence + 0.02)
        } else {
            confidence -= 0.25
            if confidence <= 0.02 {
                period = Self.fold(interval)
                confidence = 0.15
            }
        }
    }

    /// Call often, also when there is no hit. Without hits the tempo fades.
    mutating func advance(dt: Float) {
        guard dt > 0 else { return }
        sinceHit += dt
        let grace = max(1.2, 2.0 * period)
        if sinceHit > grace, confidence > 0 {
            confidence = max(0, confidence - dt * 0.6)
        }
        if confidence <= 0.02 {
            confidence = 0
            period = 0
        }
    }

    mutating func reset() {
        period = 0
        confidence = 0
        lastHit = -10
        sinceHit = 100
    }

    /// A hit distance outside the useful range is halved or doubled until it
    /// sits between about 0.3 and 1.2 seconds per beat.
    private static func fold(_ interval: Float) -> Float {
        var value = interval
        while value > 1.2 { value /= 2 }
        while value < 0.3 { value *= 2 }
        return value
    }
}
