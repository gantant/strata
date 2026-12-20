import Accelerate
import Foundation

/// The spectrum of the sound: eight bands from low to high, and how bright the
/// sound is. Each band is measured against its own recent peak, so a quiet track
/// shows as much as a loud one.
final class SpectrumAnalyzer {
    static let bandCount = 8
    static let frameSize = 1024

    /// One finished look at the sound. Values are 0...1. Each band rises fast
    /// and falls slower, so a hit shows at once and then fades.
    struct Frame {
        var bands = SIMD8<Float>()
        /// Brightness of the sound: 0 dark, 0.5 middle, 1 bright.
        var centroid: Float = 0.5
    }

    /// Where the bands start and end, in hertz. Log spaced, so a bass note and a
    /// hi-hat land in different bands.
    private static let edges: [Float] = [40, 90, 180, 360, 700, 1400, 2800, 5600, 12000]

    private let sampleRate: Float
    private let half = frameSize / 2
    private let log2n: vDSP_Length
    private var setup: FFTSetup?
    private var window: [Float]
    private var buffer: [Float]
    private var filled = 0
    private var real: [Float]
    private var imag: [Float]
    private var magnitudes: [Float]
    private var ranges: [(Int, Int)] = []
    /// The loudest band peak seen lately, in decibels.
    private var peak: Float = -90
    /// The recent peak of each band. A band far below the loudest band has no
    /// sound of its own, only leakage, and stays at zero.
    private var bandPeaks = [Float](repeating: -90, count: bandCount)
    private var bands = SIMD8<Float>()
    private var centroid: Float = 0.5

    init(sampleRate: Float = 48000) {
        self.sampleRate = sampleRate
        log2n = vDSP_Length(log2(Float(Self.frameSize)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        var w = [Float](repeating: 0, count: Self.frameSize)
        vDSP_hann_window(&w, vDSP_Length(Self.frameSize), Int32(vDSP_HANN_NORM))
        window = w
        buffer = [Float](repeating: 0, count: Self.frameSize)
        real = [Float](repeating: 0, count: half)
        imag = [Float](repeating: 0, count: half)
        magnitudes = [Float](repeating: 0, count: half)
        let binWidth = sampleRate / Float(Self.frameSize)
        for i in 0..<Self.bandCount {
            let low = max(1, Int((Self.edges[i] / binWidth).rounded()))
            let high = max(low + 1, min(half, Int((Self.edges[i + 1] / binWidth).rounded())))
            ranges.append((low, high))
        }
    }

    deinit {
        if let setup { vDSP_destroy_fftsetup(setup) }
    }

    /// Add sound. Returns a frame each time `frameSize` new samples arrive.
    /// Runs on the audio thread: it takes no memory and does no waiting.
    func push(_ samples: UnsafePointer<Float>, count: Int) -> Frame? {
        var result: Frame?
        var index = 0
        while index < count {
            let take = min(Self.frameSize - filled, count - index)
            for k in 0..<take {
                buffer[filled + k] = samples[index + k]
            }
            filled += take
            index += take
            if filled == Self.frameSize {
                result = analyze()
                filled = 0
            }
        }
        return result
    }

    func reset() {
        for k in 0..<Self.frameSize { buffer[k] = 0 }
        filled = 0
        bands = .zero
        centroid = 0.5
        peak = -90
        for i in 0..<Self.bandCount { bandPeaks[i] = -90 }
    }

    private func analyze() -> Frame {
        guard let setup else { return Frame(bands: bands, centroid: centroid) }
        // Window the frame, then hand it to vDSP as pairs: even samples in
        // `real`, odd samples in `imag`. That is the packing a real transform
        // of 512 values expects.
        for k in 0..<half {
            real[k] = buffer[2 * k] * window[2 * k]
            imag[k] = buffer[2 * k + 1] * window[2 * k + 1]
        }
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                guard let r = rp.baseAddress, let im = ip.baseAddress else { return }
                var split = DSPSplitComplex(realp: r, imagp: im)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }

        // One square root per bin, used by both the bands and the brightness.
        for k in 0..<half {
            magnitudes[k] = sqrtf(real[k] * real[k] + imag[k] * imag[k])
        }

        // Mean magnitude per band.
        var sums = SIMD8<Float>()
        for i in 0..<Self.bandCount {
            let range = ranges[i]
            var total: Float = 0
            for k in range.0..<range.1 {
                total += magnitudes[k]
            }
            sums[i] = total / Float(range.1 - range.0)
        }

        // Brightness: the mean frequency of the sound, up to 12 kHz, on a log
        // scale. 0.5 is about 850 Hz.
        var weighted: Float = 0
        var weight: Float = 0
        let binWidth = sampleRate / Float(Self.frameSize)
        for k in 1..<half {
            let frequency = Float(k) * binWidth
            if frequency > 12000 { break }
            let magnitude = magnitudes[k]
            weighted += frequency * magnitude
            weight += magnitude
        }

        // Bands in decibels, against one shared recent peak, over 42 dB. The
        // peak falls slowly, so the bands follow the track from loud to quiet.
        var dbs = SIMD8<Float>()
        var loudest: Float = -90
        for i in 0..<Self.bandCount {
            let db = 20 * log10f(max(sums[i], 1e-7))
            dbs[i] = db
            loudest = max(loudest, db)
        }
        peak = max(loudest, peak - 0.12)
        for i in 0..<Self.bandCount {
            bandPeaks[i] = max(dbs[i], bandPeaks[i] - 0.12)
            let target: Float
            if bandPeaks[i] < peak - 48 {
                target = 0
            } else {
                target = min(max((dbs[i] - (bandPeaks[i] - 30)) / 30, 0), 1)
            }
            let rate: Float = target > bands[i] ? 0.6 : 0.10
            bands[i] += (target - bands[i]) * rate
        }

        if weight > 1e-3 {
            let hz = weighted / weight
            let position = min(max(log2f(max(hz, 60) / 60) / log2f(12000 / 60), 0), 1)
            centroid += (position - centroid) * 0.05
        } else {
            // No sound: the brightness glides back to the middle.
            centroid += (0.5 - centroid) * 0.006
        }

        return Frame(bands: bands, centroid: centroid)
    }
}
