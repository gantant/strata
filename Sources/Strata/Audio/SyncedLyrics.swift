import Foundation
import QuartzCore

/// One word of a synced lyric line, with the time in the song when it starts.
struct TimedWord: Equatable, Sendable {
    var text: String
    var time: TimeInterval
}

/// One synced lyric line: when it appears, when it leaves, and when each word
/// is sung.
struct TimedLine: Equatable, Sendable {
    var start: TimeInterval
    var end: TimeInterval
    var words: [TimedWord]
}

/// Reads LRC text (the timestamped lyric format) into lines.
enum LRCParser {
    static let maxWords = 14

    static func parse(_ text: String, duration: Double) -> [TimedLine] {
        struct Raw {
            var time: Double
            var text: String
            var enhanced: [TimedWord]?
        }
        var raws: [Raw] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            var rest = Substring(line)
            var stamps: [Double] = []
            var metadata = false
            while rest.hasPrefix("[") {
                guard let close = rest.firstIndex(of: "]") else { break }
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                rest = rest[rest.index(after: close)...]
                if let time = stamp(tag) {
                    stamps.append(time)
                } else {
                    metadata = true
                    break
                }
            }
            guard !metadata, !stamps.isEmpty else { continue }
            let content = rest.trimmingCharacters(in: .whitespaces)
            let enhanced = content.contains("<") ? wordTags(content) : nil
            for time in stamps {
                raws.append(Raw(time: time, text: content, enhanced: enhanced))
            }
        }
        raws.sort { $0.time < $1.time }

        var lines: [TimedLine] = []
        for (index, raw) in raws.enumerated() {
            var words: [TimedWord]
            var explicit = false
            if let enhanced = raw.enhanced, !enhanced.isEmpty {
                words = Array(enhanced.prefix(maxWords))
                explicit = true
            } else {
                let texts = raw.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard !texts.isEmpty else { continue }
                words = Array(texts.prefix(maxWords)).map { TimedWord(text: $0, time: raw.time) }
            }
            guard !words.isEmpty else { continue }

            // The next timestamp, even of an empty line, marks the end of this line.
            var nextTime: Double?
            var next = index + 1
            while next < raws.count {
                if raws[next].time > raw.time + 0.001 {
                    nextTime = raws[next].time
                    break
                }
                next += 1
            }

            let characters = raw.text.count
            let estimate = raw.time + max(1.2, Double(characters) * 0.11 + 0.35)
            let singEnd: Double
            if explicit {
                let last = max(raw.time, words.last?.time ?? raw.time)
                singEnd = min(nextTime ?? (last + 0.8), max(last + 0.35, raw.time + 0.8))
            } else {
                singEnd = min(nextTime ?? estimate, estimate)
                let total = Double(max(characters, 1))
                var cursor = 0
                for k in words.indices {
                    let fraction = Double(cursor) / total
                    words[k].time = raw.time + (singEnd - raw.time) * fraction
                    cursor += words[k].text.count + 1
                }
            }
            let hold = singEnd + 0.8
            var end: Double
            if let nextTime {
                end = min(nextTime, hold)
            } else if duration > raw.time {
                end = min(duration, hold)
            } else {
                end = hold
            }
            end = max(end, (words.last?.time ?? raw.time) + 0.4)
            lines.append(TimedLine(start: raw.time, end: end, words: words))
        }
        return lines
    }

    /// "[mm:ss.xx]" or "[mm:ss]" inside the brackets.
    private static func stamp(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]),
              minutes >= 0, seconds >= 0
        else { return nil }
        return minutes * 60 + seconds
    }

    /// Word tags inside a line, as in "<00:12.34>Hello <00:12.80>world".
    private static func wordTags(_ content: String) -> [TimedWord]? {
        var words: [TimedWord] = []
        var rest = Substring(content)
        var currentTime: Double?
        var text = ""
        while let open = rest.firstIndex(of: "<") {
            text += rest[rest.startIndex..<open]
            guard let close = rest[open...].firstIndex(of: ">") else { return nil }
            let tag = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]
            if let time = stamp(tag) {
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty, let currentTime {
                    words.append(TimedWord(text: trimmed, time: currentTime))
                }
                currentTime = time
                text = ""
            } else {
                text += "<" + tag + ">"
            }
        }
        text += rest
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let currentTime {
            words.append(TimedWord(text: trimmed, time: currentTime))
        }
        return words.isEmpty ? nil : words
    }
}

/// Keeps the lyrics in step with what Apple Music plays.
///
/// A small AppleScript process reads the track and the playback position from
/// Music a little more than twice a second. When the track changes, the synced
/// lyrics are looked up on LRCLIB (an open lyrics database) using only the
/// track name, artist, album and length. The current line is then carved into
/// the blob word by word at the times in the lyric file.
///
/// When Music is not playing, or has no synced lyrics for the track, the board
/// stays in its normal mode and the on-device speech listener is the fallback.
final class MusicLyrics {
    static let shared = MusicLyrics()

    private struct Playback {
        var valid = false
        var playing = false
        var position: Double = 0
        var anchorClock: TimeInterval = 0
    }

    private struct Entry: Decodable {
        let syncedLyrics: String?
        let duration: Double?
    }

    /// A line is shown this much before its first word, so the old line can
    /// fade out before the new one appears.
    private static let lead: TimeInterval = 0.26

    private static let script = """
    set sep to tab
    repeat
        set msg to ""
        if application "Music" is running then
            tell application "Music"
                try
                    set pstate to (player state as string)
                    if pstate is "stopped" then
                        set msg to "STRATA" & sep & "stopped" & sep & "" & sep & "" & sep & "" & sep & "0" & sep & "0"
                    else
                        set t to current track
                        set msg to "STRATA" & sep & pstate & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & ((duration of t) as string) & sep & ((player position) as string)
                    end if
                on error
                    set msg to "STRATA" & sep & "stopped" & sep & "" & sep & "" & sep & "" & sep & "0" & sep & "0"
                end try
            end tell
        else
            set msg to "STRATA" & sep & "stopped" & sep & "" & sep & "" & sep & "" & sep & "0" & sep & "0"
        end if
        log msg
        delay 0.4
    end repeat
    """

    private let queue = DispatchQueue(label: "studio.strata.musiclyrics", qos: .utility)
    private var wanted = false

    // Music reader process.
    private var process: Process?
    private var pipe: Pipe?
    private var readBuffer = Data()
    private var ticker: DispatchSourceTimer?

    // Network.
    private var session: URLSession?
    private var fetchTask: URLSessionDataTask?
    private var fetchGeneration = 0
    private var cache: [String: [TimedLine]] = [:]

    // Queue state.
    private var playback = Playback()
    private var trackKey = ""
    private var lines: [TimedLine] = []
    private var syncedMode = false
    private var shownLine: Int?

    // MARK: - Control

    /// Start watching Music. Called by SystemAudio when the tap starts.
    func start() {
        queue.async { [weak self] in
            guard let self, !self.wanted else { return }
            self.wanted = true
            self.launchScript()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.ticker = timer
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wanted = false
            self.ticker?.cancel()
            self.ticker = nil
            self.shutScript()
            self.fetchGeneration += 1
            self.fetchTask?.cancel()
            self.fetchTask = nil
            self.trackKey = ""
            self.lines = []
            self.playback = Playback()
            self.shownLine = nil
            if self.syncedMode {
                self.syncedMode = false
                LyricBoard.shared.endTimed()
                Lyricist.shared.resume()
            }
        }
    }

    // MARK: - Music reader

    private func launchScript() {
        shutScript()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", MusicLyrics.script]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.queue.async { self?.ingest(data) }
        }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return
        }
        self.process = process
        self.pipe = pipe
    }

    private func shutScript() {
        pipe?.fileHandleForReading.readabilityHandler = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        pipe = nil
        readBuffer.removeAll()
    }

    private func ingest(_ data: Data) {
        readBuffer.append(data)
        while let newline = readBuffer.firstIndex(of: 0x0A) {
            let lineData = readBuffer.subdata(in: readBuffer.startIndex..<newline)
            readBuffer.removeSubrange(readBuffer.startIndex...newline)
            guard let line = String(data: lineData, encoding: .utf8),
                  let marker = line.range(of: "STRATA\t") else { continue }
            let fields = line[marker.upperBound...]
                .split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard fields.count >= 6 else { continue }
            handle(state: fields[0], title: fields[1], artist: fields[2], album: fields[3],
                   duration: Double(fields[4]) ?? 0, position: Double(fields[5]) ?? 0,
                   at: CACurrentMediaTime())
        }
    }

    private func handle(state: String, title: String, artist: String, album: String,
                        duration: Double, position: Double, at now: TimeInterval) {
        guard state != "stopped", !title.isEmpty else {
            clearTrack()
            return
        }
        let key = "\(artist.lowercased())|\(title.lowercased())|\(Int(duration.rounded()))"
        if key != trackKey {
            leaveTrack()
            trackKey = key
            startFetch(title: title, artist: artist, album: album, duration: duration, key: key)
        }
        let playing = state == "playing"
        let expected = expectedPosition(at: now)
        let jump = !playback.valid || abs(position - expected) > 0.9 || playing != playback.playing
        playback.valid = true
        playback.playing = playing
        playback.position = position
        playback.anchorClock = now
        if jump { evaluate(force: true, at: now) }
    }

    // MARK: - LRCLIB

    private func startFetch(title: String, artist: String, album: String,
                            duration: Double, key: String) {
        fetchGeneration += 1
        let generation = fetchGeneration
        fetchTask?.cancel()
        fetchTask = nil
        if let cached = cache[key] {
            apply(cached, key: key)
            return
        }
        guard !title.isEmpty else { return }

        let session = self.session ?? {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 20
            config.httpAdditionalHeaders = ["User-Agent": "Strata/1.0 (https://github.com/gantant/strata)"]
            let value = URLSession(configuration: config)
            self.session = value
            return value
        }()

        func load(_ url: URL, _ completion: @escaping (Data?) -> Void) -> URLSessionDataTask {
            let task = session.dataTask(with: url) { data, response, error in
                guard error == nil, let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode) else {
                    completion(nil)
                    return
                }
                completion(data)
            }
            task.resume()
            return task
        }

        var get = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [URLQueryItem(name: "track_name", value: title),
                     URLQueryItem(name: "artist_name", value: artist)]
        if !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        if duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        get.queryItems = items
        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [URLQueryItem(name: "track_name", value: title),
                             URLQueryItem(name: "artist_name", value: artist)]
        guard let getURL = get.url, let searchURL = search.url else { return }

        fetchTask = load(getURL) { [weak self] data in
            guard let self else { return }
            self.queue.async {
                guard self.fetchGeneration == generation, self.trackKey == key else { return }
                if let data,
                   let entry = try? JSONDecoder().decode(Entry.self, from: data),
                   let synced = entry.syncedLyrics, !synced.isEmpty {
                    let parsed = LRCParser.parse(synced, duration: entry.duration ?? duration)
                    if !parsed.isEmpty {
                        self.apply(parsed, key: key)
                        return
                    }
                }
                // The exact lookup failed: search, then take the closest match.
                self.fetchTask = load(searchURL) { data in
                    self.queue.async {
                        guard self.fetchGeneration == generation, self.trackKey == key else { return }
                        var parsed: [TimedLine] = []
                        if let data,
                           let entries = try? JSONDecoder().decode([Entry].self, from: data) {
                            let candidates = entries.filter { entry in
                                guard let synced = entry.syncedLyrics, !synced.isEmpty else { return false }
                                if let d = entry.duration, duration > 0 { return abs(d - duration) <= 6.0 }
                                return true
                            }
                            if let best = candidates.min(by: {
                                abs(($0.duration ?? duration) - duration) < abs(($1.duration ?? duration) - duration)
                            }), let synced = best.syncedLyrics {
                                parsed = LRCParser.parse(synced, duration: best.duration ?? duration)
                            }
                        }
                        self.apply(parsed, key: key)
                    }
                }
            }
        }
    }

    private func apply(_ parsed: [TimedLine], key: String) {
        guard key == trackKey else { return }
        cache[key] = parsed
        fetchTask = nil
        guard !parsed.isEmpty else { return } // speech stays the fallback
        lines = parsed
        syncedMode = true
        shownLine = nil
        Lyricist.shared.pause()
        evaluate(force: true, at: CACurrentMediaTime())
    }

    // MARK: - Line timing

    private func tick() {
        guard wanted else { return }
        evaluate(force: false, at: CACurrentMediaTime())
    }

    private func expectedPosition(at now: TimeInterval) -> Double {
        guard playback.valid else { return 0 }
        guard playback.playing else { return playback.position }
        return playback.position + (now - playback.anchorClock)
    }

    private func evaluate(force: Bool, at now: TimeInterval) {
        guard syncedMode else { return }
        guard playback.valid, playback.playing else {
            if force || shownLine != nil {
                shownLine = nil
                LyricBoard.shared.showTimed([])
            }
            return
        }
        let position = expectedPosition(at: now)
        var index: Int?
        if let last = lines.lastIndex(where: { $0.start - MusicLyrics.lead <= position }) {
            if position < lines[last].end - MusicLyrics.lead { index = last }
        }
        if force || index != shownLine {
            shownLine = index
            if let index {
                let line = lines[index]
                // Clock time at which the line starts in the song.
                let base = playback.anchorClock + (line.start - playback.position)
                let words = line.words.map { word in
                    HeardWord(text: word.text, birth: base + (word.time - line.start))
                }
                LyricBoard.shared.showTimed(words)
            } else {
                LyricBoard.shared.showTimed([])
            }
        }
    }

    private func leaveTrack() {
        fetchGeneration += 1
        fetchTask?.cancel()
        fetchTask = nil
        lines = []
        playback = Playback()
        shownLine = nil
        if syncedMode {
            syncedMode = false
            LyricBoard.shared.endTimed()
            Lyricist.shared.resume()
        }
    }

    private func clearTrack() {
        guard !trackKey.isEmpty || syncedMode else { return }
        leaveTrack()
        trackKey = ""
    }
}
