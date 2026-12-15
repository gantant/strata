import AVFoundation
import Foundation
import Speech

/// One word heard in the music. `birth` is the moment it starts to carve in.
struct HeardWord: Equatable, Sendable {
    var text: String
    var birth: TimeInterval
}

/// The words on screen now, and a number that changes with each new phrase.
struct LyricSnapshot: Equatable, Sendable {
    var generation: Int = 0
    var words: [HeardWord] = []
    var lastBirth: TimeInterval = 0
}

/// The current phrase, shared by the preview and the desktop wallpaper.
final class LyricBoard {
    static let maxWords = 6
    static let maxCharacters = 32
    static let idleHold: TimeInterval = 5.0

    private var lock = os_unfair_lock_s()
    private var state = LyricSnapshot()

    func append(_ raw: String, at now: TimeInterval) {
        let word = LyricBoard.clean(raw)
        guard !word.isEmpty else { return }
        os_unfair_lock_lock(&lock)
        if !state.words.isEmpty, now - state.lastBirth > LyricBoard.idleHold {
            state.generation += 1
            state.words.removeAll(keepingCapacity: true)
        }
        if !state.words.isEmpty {
            let chars = state.words.reduce(0) { $0 + $1.text.count } + state.words.count - 1
            if state.words.count >= LyricBoard.maxWords
                || chars + 1 + word.count > LyricBoard.maxCharacters {
                state.generation += 1
                state.words.removeAll(keepingCapacity: true)
            }
        }
        state.words.append(HeardWord(text: word, birth: now))
        state.lastBirth = now
        os_unfair_lock_unlock(&lock)
    }

    /// The recognizer changed its mind about the last word.
    func replaceLast(_ raw: String) {
        let word = LyricBoard.clean(raw)
        guard !word.isEmpty else { return }
        os_unfair_lock_lock(&lock)
        if !state.words.isEmpty {
            state.words[state.words.count - 1].text = word
        }
        os_unfair_lock_unlock(&lock)
    }

    /// Remove a phrase that has been quiet for a while.
    func clearIfIdle(at now: TimeInterval) {
        os_unfair_lock_lock(&lock)
        if !state.words.isEmpty, now - state.lastBirth > LyricBoard.idleHold {
            state.generation += 1
            state.words.removeAll()
            state.lastBirth = 0
        }
        os_unfair_lock_unlock(&lock)
    }

    func clear() {
        os_unfair_lock_lock(&lock)
        state.generation += 1
        state.words.removeAll()
        state.lastBirth = 0
        os_unfair_lock_unlock(&lock)
    }

    func snapshot() -> LyricSnapshot {
        os_unfair_lock_lock(&lock)
        let copy = state
        os_unfair_lock_unlock(&lock)
        return copy
    }

    /// Words only: no punctuation at the edges, no stray spaces.
    private static func clean(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.trimmingCharacters(in: .punctuationCharacters)
    }
}

/// Listens to the words in the music with the speech recognizer of macOS. It
/// runs only while the audio tap runs. The tap copies the sound into a small
/// ring buffer, and this class feeds short pieces of it to the recognizer.
/// Each partial result adds its new words to the board, so the words on screen
/// follow the voice.
///
/// Recognition runs on this Mac only. If Speech Recognition permission is
/// refused, or the language has no local model, nothing is heard: the picture
/// and the other reactions still work.
final class Lyricist {
    static let shared = Lyricist()

    private let queue = DispatchQueue(label: "studio.strata.lyrics", qos: .utility)
    private let board = LyricBoard()
    private let mock = CommandLine.arguments.contains("--mock-lyrics")

    // Ring buffer: written by the audio thread, read by the lyric queue.
    private var ringLock = os_unfair_lock_s()
    private let ringCapacity = 1 << 17
    private var ring = [Float](repeating: 0, count: 1 << 17)
    private var ringWrite = 0
    private var ringCount = 0
    private var ringRate: Double = 48000
    private var accepting = false

    // Owned by the lyric queue.
    private var wanted = false
    private var listening = false
    private var timer: DispatchSourceTimer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var requestRate: Double = 0
    private var requestSeconds: Double = 0
    private var pushedCount = 0
    private var previousTexts: [String] = []
    private var scratch = [Float](repeating: 0, count: 1 << 14)
    private var mockIndex = 0

    // MARK: - Control

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wanted = true
            if self.mock {
                self.startMock()
                return
            }
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized:
                self.begin()
            case .notDetermined:
                SFSpeechRecognizer.requestAuthorization { [weak self] status in
                    self?.queue.async {
                        guard let self, self.wanted, status == .authorized else { return }
                        self.begin()
                    }
                }
            default:
                break
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wanted = false
            self.listening = false
            os_unfair_lock_lock(&self.ringLock)
            self.accepting = false
            self.ringCount = 0
            self.ringWrite = 0
            os_unfair_lock_unlock(&self.ringLock)
            self.timer?.cancel()
            self.timer = nil
            self.request?.endAudio()
            self.task?.cancel()
            self.request = nil
            self.task = nil
            self.recognizer = nil
            self.requestSeconds = 0
            self.board.clear()
        }
    }

    // MARK: - Audio from the tap

    /// Runs on the audio thread: a short copy into the ring, then return.
    func feed(_ samples: UnsafePointer<Float>, count: Int, rate: Float) {
        guard count > 0 else { return }
        os_unfair_lock_lock(&ringLock)
        if accepting {
            if rate > 0 { ringRate = Double(rate) }
            let take = min(count, ringCapacity)
            let start = count - take
            for k in 0..<take {
                ring[ringWrite] = samples[start + k]
                ringWrite += 1
                if ringWrite == ringCapacity { ringWrite = 0 }
            }
            ringCount = min(ringCount + take, ringCapacity)
        }
        os_unfair_lock_unlock(&ringLock)
    }

    func snapshot() -> LyricSnapshot {
        board.snapshot()
    }

    // MARK: - Recognition

    private func begin() {
        guard wanted, !listening else { return }
        guard let recognizer = Lyricist.makeRecognizer() else { return }
        self.recognizer = recognizer
        listening = true
        os_unfair_lock_lock(&ringLock)
        ringWrite = 0
        ringCount = 0
        accepting = true
        os_unfair_lock_unlock(&ringLock)
        startRequest()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(60), repeating: .milliseconds(60))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    /// Local only: the user's language when it has a local model, else US
    /// English. `nil` means no lyrics rather than sending sound to a server.
    private static func makeRecognizer() -> SFSpeechRecognizer? {
        var identifiers: [String] = []
        if let preferred = Locale.preferredLanguages.first { identifiers.append(preferred) }
        identifiers.append(Locale.current.identifier)
        identifiers.append("en-US")
        for identifier in identifiers {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)) else { continue }
            if recognizer.supportsOnDeviceRecognition { return recognizer }
        }
        return nil
    }

    private func startRequest() {
        task?.cancel()
        task = nil
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.taskHint = .dictation
        self.request = request
        pushedCount = 0
        previousTexts = []
        requestSeconds = 0
        os_unfair_lock_lock(&ringLock)
        requestRate = ringRate
        os_unfair_lock_unlock(&ringLock)

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.queue.async {
                guard let self, self.request === request, self.listening else { return }
                if let result {
                    self.consume(result)
                    if result.isFinal { self.startRequest() }
                } else if error != nil {
                    // A request can stop for many small reasons. Start again
                    // after a pause; speech is best effort.
                    self.queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        guard let self, self.request === request, self.listening, self.wanted else { return }
                        self.startRequest()
                    }
                }
            }
        }
    }

    private func tick() {
        guard listening, wanted else { return }
        board.clearIfIdle(at: CACurrentMediaTime())
        drain()
        // A recognition request is meant for a short passage. Start a fresh one
        // before the old one ends, and keep the words already on screen.
        if requestSeconds >= 55 { startRequest() }
    }

    private func drain() {
        while true {
            os_unfair_lock_lock(&ringLock)
            let count = min(ringCount, scratch.count)
            let rate = ringRate
            if count == 0 {
                os_unfair_lock_unlock(&ringLock)
                return
            }
            if abs(rate - requestRate) > 0.5 {
                os_unfair_lock_unlock(&ringLock)
                startRequest()
                return
            }
            var read = ringWrite - ringCount
            if read < 0 { read += ringCapacity }
            for k in 0..<count {
                scratch[k] = ring[read]
                read += 1
                if read == ringCapacity { read = 0 }
            }
            ringCount -= count
            os_unfair_lock_unlock(&ringLock)

            guard let request,
                  let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                             channels: 1, interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let channel = buffer.floatChannelData?[0]
            else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            scratch.withUnsafeBufferPointer { source in
                if let base = source.baseAddress {
                    channel.update(from: base, count: count)
                }
            }
            request.append(buffer)
            requestSeconds += Double(count) / rate
            if count < scratch.count { return }
        }
    }

    /// A new partial result holds every word of the request. Words already sent
    /// to the board stay as they are; the last one may still change.
    private func consume(_ result: SFSpeechRecognitionResult) {
        let texts = result.bestTranscription.segments
            .map { $0.substring.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let now = CACurrentMediaTime()
        if texts.count > pushedCount {
            for index in pushedCount..<texts.count {
                board.append(texts[index], at: now)
            }
        } else if texts.count == pushedCount, pushedCount > 0,
                  texts[pushedCount - 1] != previousTexts[pushedCount - 1] {
            board.replaceLast(texts[pushedCount - 1])
        }
        pushedCount = texts.count
        previousTexts = texts
    }

    // MARK: - Mock lyrics for tests

    private func startMock() {
        guard !listening else { return }
        listening = true
        mockIndex = 0
        let words = ["we", "are", "made", "of", "starlight", "and", "slow", "fire",
                     "carved", "out", "of", "the", "blob", "tonight",
                     "let", "the", "music", "shape", "the", "words"]
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.35, repeating: 0.40)
        timer.setEventHandler { [weak self] in
            guard let self, self.wanted else { return }
            let now = CACurrentMediaTime()
            self.board.append(words[self.mockIndex % words.count], at: now)
            self.mockIndex += 1
            self.board.clearIfIdle(at: now)
        }
        timer.resume()
        self.timer = timer
    }
}
