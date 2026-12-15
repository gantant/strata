import CoreAudio
import Foundation

/// Levels taken from the system audio mix (Apple Music, a browser, anything that
/// plays). The wallpaper uses them to breathe with the music.
///
/// Capture is a private Core Audio tap: no driver, no routing change, and the
/// app's own sound is left out. The first start asks for "System Audio
/// Recording" permission once. A denied permission gives silence, not a crash.
struct AudioReaction: Equatable, Sendable {
    /// Overall loudness, 0...1.
    var level: Float = 0
    /// Low band energy, 0...1.
    var bass: Float = 0
    /// Short transient on a bass hit, 0...1.
    var beat: Float = 0
    /// Loudness against this track's own average, 0...1. This is what makes a
    /// quiet song swell as much as a loud one.
    var drive: Float = 0
    /// Spectrum bands, low to high, 0...1.
    var bands = SIMD8<Float>()
    /// Brightness of the sound: 0 dark, 0.5 middle, 1 bright.
    var centroid: Float = 0.5
    /// Seconds per beat. Zero while the tempo is unknown.
    var period: Float = 0
    /// How sure the tempo is, 0...1.
    var confidence: Float = 0
}

final class SystemAudio {
    static let shared = SystemAudio()

    /// `--mock-audio` feeds a synthetic pulse instead of the speakers, for tests.
    private let mock = CommandLine.arguments.contains("--mock-audio")

    private(set) var isRunning = false
    private(set) var lastError: String?

    private var lock = os_unfair_lock_s()
    private var state = AudioReaction()

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var outputListener: AudioObjectPropertyListenerBlock?

    // Analysis state. Touched by the audio thread, reset on start and stop.
    private var lowPass: Float = 0
    private var midPass: Float = 0
    private var levelState: Float = 0
    private var bassState: Float = 0
    private var beatState: Float = 0
    private var driveState: Float = 0
    /// Long running average loudness of what the user is playing.
    private var referenceLevel: Float = 0
    private var lowAverage: Float = 0
    private var midAverage: Float = 0
    private var highAverage: Float = 0
    private var positionSeconds: Double = 0
    private var lastBeatSeconds: Double = 0
    private var bands = SIMD8<Float>()
    private var centroid: Float = 0.5
    private var spectrum = SpectrumAnalyzer(sampleRate: 48000)
    private var tempo = BeatTracker()
    private var tapRate: Double = 0
    /// Copy of the left channel of the last block, for the spectrum.
    private var mono = [Float](repeating: 0, count: 16384)

    // MARK: - Control

    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        lastError = nil
        if mock {
            isRunning = true
            return true
        }
        do {
            try createTap()
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            isRunning = false
            return false
        }
        isRunning = true
        observeDefaultOutput()
        return true
    }

    func stop() {
        guard isRunning else { return }
        if !mock { teardown() }
        isRunning = false
        resetAnalysis()
        os_unfair_lock_lock(&lock)
        state = AudioReaction()
        os_unfair_lock_unlock(&lock)
    }

    /// Current smoothed levels. Safe to call from any thread, every frame.
    func reaction() -> AudioReaction {
        if mock {
            if let fixed = ProcessInfo.processInfo.environment["STRATA_MOCK_BEAT"],
               let value = Float(fixed) {
                return AudioReaction(level: 0.4 + 0.4 * value, bass: value, beat: value,
                                     drive: 0.45 + 0.5 * value, bands: SIMD8(repeating: value),
                                     centroid: 0.5, period: 0, confidence: 0)
            }
            let t = Float(Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000))
            // Slow bars, a moving spectrum, and a hit every 2 s.
            let bass = 0.35 + 0.35 * sin(t * 1.1)
            let hit = pow(max(0, sin(t * 3.1416)), 6)
            var mockBands = SIMD8<Float>()
            for i in 0..<8 {
                let phase = t * (0.9 + 0.23 * Float(i)) + Float(i) * 1.7
                let extra = hit * (i < 2 ? 0.4 : 0.15)
                mockBands[i] = min(1, max(0, 0.3 + 0.3 * sin(phase) + extra))
            }
            let mockCentroid = 0.5 + 0.25 * sin(t * 0.7)
            return AudioReaction(level: 0.4 + 0.3 * bass, bass: min(1, bass + hit * 0.6),
                                 beat: hit, drive: 0.45 + 0.4 * bass + hit * 0.3,
                                 bands: mockBands, centroid: mockCentroid, period: 0.5, confidence: 0.8)
        }
        os_unfair_lock_lock(&lock)
        let snapshot = state
        os_unfair_lock_unlock(&lock)
        return snapshot
    }

    // MARK: - Tap

    private func createTap() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: ownProcess())
        description.isPrivate = true
        description.muteBehavior = .unmuted
        description.name = "Strata"

        var tap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &tap)
        guard tapStatus == noErr, tap != AudioObjectID(kAudioObjectUnknown) else {
            throw TapError.failed("System audio is not available. Allow it in System Settings > Privacy & Security > System Audio Recording.")
        }
        tapID = tap

        let output = try Self.defaultOutputDevice()
        let outputUID = try Self.deviceUID(output)
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Strata System Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]

        var device = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device)
        guard aggregateStatus == noErr, device != AudioObjectID(kAudioObjectUnknown) else {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw TapError.failed("Could not start the audio mixer (error \(aggregateStatus)).")
        }
        aggregateID = device

        var proc: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { [weak self] _, input, _, _, _ in
            self?.ingest(input)
        }
        guard procStatus == noErr, let proc else {
            teardown()
            throw TapError.failed("Could not read the audio tap (error \(procStatus)).")
        }
        ioProcID = proc

        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioObjectGetPropertyData(device, &formatAddress, 0, nil, &formatSize, &asbd) == noErr {
            tapRate = asbd.mSampleRate
        }
        spectrum = SpectrumAnalyzer(sampleRate: Float(tapRate > 0 ? tapRate : 48000))

        let startStatus = AudioDeviceStart(device, proc)
        guard startStatus == noErr else {
            teardown()
            throw TapError.failed("Could not start the audio tap (error \(startStatus)).")
        }
        resetAnalysis()
    }

    private func teardown() {
        if let listener = outputListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
            outputListener = nil
        }
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            if let proc = ioProcID {
                AudioDeviceStop(aggregateID, proc)
                AudioDeviceDestroyIOProcID(aggregateID, proc)
                ioProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    /// Headphones unplugged, AirPods connected: the tap follows the output.
    private func observeDefaultOutput() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.isRunning, !self.mock else { return }
                self.teardown()
                do {
                    try self.createTap()
                    self.observeDefaultOutput()
                    self.lastError = nil
                } catch {
                    self.isRunning = false
                    self.lastError = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                }
            }
        }
        outputListener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
    }

    // MARK: - Analysis

    /// Runs on the audio thread. Three one-pole filters split the sound into low,
    /// middle and high bands; mean square gives each band's energy. A copy of
    /// the left channel goes to the spectrum analyzer. No allocation.
    ///
    /// The tap hands over one buffer of interleaved stereo sound, so the frames
    /// of one channel are the floats divided by the number of channels.
    ///
    /// The beat is the largest rise of any band above its own short average, so
    /// kicks, snares, claps, hats and loud consonants all count, not only bass.
    private func ingest(_ data: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
        guard let first = list.first, let raw = first.mData else { return }
        let channels = max(Int(first.mNumberChannels), 1)
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
        guard frames > 0, frames <= mono.count else { return }
        let samples = raw.assumingMemoryBound(to: Float.self)
        let rate: Float = Float(tapRate > 0 ? tapRate : 48000)

        let lowCoefficient: Float = 1 - exp(-2 * Float.pi * 110 / rate)
        let midCoefficient: Float = 1 - exp(-2 * Float.pi * 1600 / rate)

        var sumSquares: Float = 0
        var lowAbs: Float = 0
        var lowSquares: Float = 0
        var midSquares: Float = 0
        var highSquares: Float = 0
        var processed = 0
        var index = 0
        let total = frames * channels
        while index < total {
            let x = samples[index]
            mono[processed] = x
            lowPass += (x - lowPass) * lowCoefficient
            midPass += (x - midPass) * midCoefficient
            let low = lowPass
            let mid = midPass - lowPass
            let high = x - midPass
            sumSquares += x * x
            lowAbs += abs(low)
            lowSquares += low * low
            midSquares += mid * mid
            highSquares += high * high
            processed += 1
            index += channels
        }
        guard processed > 0 else { return }
        let count = Float(processed)
        positionSeconds += Double(processed) / Double(rate)

        let rms = (sumSquares / count).squareRoot()
        let level = Self.normalize(rms, floorDB: -52, rangeDB: 44)
        let bass = Self.normalize(lowAbs / count, floorDB: -58, rangeDB: 52)

        levelState = Self.follow(levelState, level, attack: 0.55, release: 0.10)
        bassState = Self.follow(bassState, bass, attack: 0.55, release: 0.10)

        // How loud the track is on average, so a quiet song still reaches the
        // top of the range. Slow: it follows the song, not the second.
        referenceLevel += (level - referenceLevel) * (level > referenceLevel ? 0.0012 : 0.0006)
        let relative = min(max(level / max(referenceLevel, 0.22), 0), 1)
        driveState = Self.follow(driveState, relative, attack: 0.05, release: 0.012)

        // Short band averages: about 80 to 120 ms, so a held note stops counting
        // as a hit soon after it starts.
        let lowEnergy = lowSquares / count
        let midEnergy = midSquares / count
        let highEnergy = highSquares / count
        lowAverage += (lowEnergy - lowAverage) * 0.12
        midAverage += (midEnergy - midAverage) * 0.13
        highAverage += (highEnergy - highAverage) * 0.16

        let lowRise = Self.rise(lowEnergy, lowAverage)
        let midRise = Self.rise(midEnergy, midAverage)
        let highRise = Self.rise(highEnergy, highAverage)
        let rise = max(lowRise, max(midRise, highRise))

        // Only a clear hit counts: the band must rise to twice its short average.
        // A steady track has small wiggles, and they must not move the mass.
        // When the tempo is known, one hit is allowed per beat, so a hi-hat
        // between two beats does not count as a second beat.
        let threshold: Float = 1.0
        let knownPeriod = tempo.period
        let locked = tempo.confidence > 0.6 && knownPeriod > 0.28 && knownPeriod < 1.4
        let gap: Double = locked ? Double(max(0.10, 0.60 * knownPeriod)) : 0.14
        var beatTarget: Float = 0
        var strong = false
        if rise > threshold, positionSeconds - lastBeatSeconds > gap {
            beatTarget = min(1, (rise - threshold) * 0.6)
            // A low or middle band hit is a kick, a snare or a clap. The tempo
            // follows those only; a hi-hat alone does not set the beat.
            strong = max(lowRise, midRise) > threshold
            lastBeatSeconds = positionSeconds
        }
        beatState = Self.follow(beatState, beatTarget, attack: 0.5, release: 0.085)

        // The spectrum and the tempo come from the same sound. The spectrum runs
        // on every 1024 samples; the tempo counts the strong hits only.
        mono.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress, let frame = spectrum.push(base, count: processed) {
                bands = frame.bands
                centroid = frame.centroid
            }
        }
        let blockSeconds = Float(processed) / rate
        if beatTarget > 0, strong {
            tempo.hit(at: Float(positionSeconds))
        }
        tempo.advance(dt: blockSeconds)

        os_unfair_lock_lock(&lock)
        state = AudioReaction(level: levelState, bass: bassState, beat: beatState, drive: driveState,
                              bands: bands, centroid: centroid,
                              period: tempo.period, confidence: tempo.confidence)
        os_unfair_lock_unlock(&lock)
    }

    private static func rise(_ energy: Float, _ average: Float) -> Float {
        (energy - average) / max(average, 1e-7)
    }

    private func resetAnalysis() {
        lowPass = 0
        midPass = 0
        levelState = 0
        bassState = 0
        beatState = 0
        driveState = 0
        referenceLevel = 0
        lowAverage = 0
        midAverage = 0
        highAverage = 0
        positionSeconds = 0
        lastBeatSeconds = 0
        bands = .zero
        centroid = 0.5
        spectrum.reset()
        tempo.reset()
    }

    private static func follow(_ current: Float, _ target: Float, attack: Float, release: Float) -> Float {
        current + (target - current) * (target > current ? attack : release)
    }

    private static func normalize(_ amplitude: Float, floorDB: Float, rangeDB: Float) -> Float {
        guard amplitude > 0 else { return 0 }
        let db = 20 * log10f(amplitude)
        return min(max((db - floorDB) / rangeDB, 0), 1)
    }

    // MARK: - Core Audio helpers

    private func ownProcess() -> [AudioObjectID] {
        guard let object = Self.processObject(for: getpid()) else { return [] }
        return [object]
    }

    private static func processObject(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object)
        guard status == noErr, object != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return object
    }

    private static func defaultOutputDevice() throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr, device != AudioObjectID(kAudioObjectUnknown) else {
            throw TapError.failed("No audio output device is available.")
        }
        return device
    }

    private static func deviceUID(_ device: AudioObjectID) throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // The property hands back a +1 CFString, so it is taken as retained.
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &uid) { pointer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let uid else {
            throw TapError.failed("Could not read the output device.")
        }
        return uid.takeRetainedValue() as String
    }

    enum TapError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case let .failed(message): return message
            }
        }
    }
}
