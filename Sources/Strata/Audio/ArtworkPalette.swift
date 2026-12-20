import AppKit
import Foundation
import StrataCore
import simd

/// Colors taken from the artwork of the track Apple Music or Spotify is playing.
///
/// The app asks the running player for the artwork only while the music reaction
/// is on, and only when a player reports a track or state change (or starts). If
/// neither app is running, nothing plays, the track has no artwork, or the user
/// refuses the Automation permission, the chosen palette simply stays.
///
/// Music gives the artwork bytes, while Spotify gives a link to the cover, which
/// the app downloads. The artwork bytes are the track key: the app compares the
/// file it gets with the file it had.
final class ArtworkPalette {
    static let shared = ArtworkPalette()

    /// Called on the main thread when the colors change. Empty means "no art".
    var onChange: (([SIMD4<Float>]) -> Void)?

    private(set) var colors: [SIMD4<Float>] = []
    private(set) var isRunning = false
    private var busy = false
    private var pendingRefresh = false
    private var lastHash = 0
    private var distributedTokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private let artworkURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("strata-artwork.img")

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastHash = 0
        // Both players post a system notification when the track or playback
        // state changes. App launch and quit also change which cover wins.
        let distributed = DistributedNotificationCenter.default()
        let playerEvents = ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo",
                            "com.spotify.client.PlaybackStateChanged"]
        for name in playerEvents {
            let token = distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            }
            distributedTokens.append(token)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundle = app?.bundleIdentifier
                if bundle == "com.apple.Music" || bundle == "com.spotify.client" {
                    self?.refresh()
                }
            }
            workspaceTokens.append(token)
        }
        refresh()
    }

    func stop() {
        isRunning = false
        let distributed = DistributedNotificationCenter.default()
        for token in distributedTokens { distributed.removeObserver(token) }
        distributedTokens.removeAll()
        let workspace = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens { workspace.removeObserver(token) }
        workspaceTokens.removeAll()
        busy = false
        pendingRefresh = false
        lastHash = 0
        if !colors.isEmpty {
            colors = []
            onChange?([])
        }
    }

    // MARK: - Read the artwork

    private func refresh() {
        guard isRunning else { return }
        guard !busy else {
            // A newer event came in while the last read ran: read once more
            // when it finishes, so the newest track is never missed.
            pendingRefresh = true
            return
        }
        busy = true
        let url = artworkURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let written = ArtworkPalette.writeArtwork(to: url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.consume(written: written, url: url)
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refresh()
                }
            }
        }
    }

    private func consume(written: Bool, url: URL) {
        guard isRunning else { return }
        guard written, let data = try? Data(contentsOf: url), !data.isEmpty,
              let image = NSImage(data: data)
        else {
            if !colors.isEmpty {
                colors = []
                onChange?([])
            }
            lastHash = 0
            return
        }

        let hash = data.hashValue
        guard hash != lastHash else { return }
        lastHash = hash

        let stops = ArtworkPalette.stops(from: image)
        // Two is enough: a cover of one color still has its base and its color.
        // Never keep the last track's colors when this cover gives too few.
        guard stops.count >= 2 else {
            if !colors.isEmpty {
                colors = []
                onChange?([])
            }
            return
        }
        colors = stops
        onChange?(stops)
    }

    private enum Source {
        case music
        case spotify
    }

    /// One player's answer: whether it is playing, and where the cover is.
    private struct Candidate {
        let source: Source
        let playing: Bool
        let remoteURL: URL?
    }

    /// Asks the running players for the artwork of the current track and writes
    /// the bytes to `url`. Runs out of process, so a slow answer never freezes
    /// the picture. When both players run, the one that is playing wins.
    private static func writeArtwork(to url: URL) -> Bool {
        var candidates: [Candidate] = []
        if isRunning("com.apple.Music"), let music = musicArtwork(to: url) {
            candidates.append(music)
        }
        if isRunning("com.spotify.client"), let spotify = spotifyArtwork() {
            candidates.append(spotify)
        }
        guard let chosen = candidates.first(where: \.playing) ?? candidates.first else { return false }
        switch chosen.source {
        case .music:
            // The script wrote the bytes to `url` already.
            return true
        case .spotify:
            guard let remote = chosen.remoteURL else { return false }
            return download(remote, to: url)
        }
    }

    private static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Music gives the artwork bytes directly. File work stays outside the tell
    /// block: inside it, Music is asked to handle POSIX file and write, which
    /// fails. A refused Automation permission shows as an error and no art.
    private static func musicArtwork(to url: URL) -> Candidate? {
        let script = """
        try
            tell application "Music"
                if not running then return "ERR|NOMUSIC"
                set pstate to (player state as string)
                set t to current track
                set d to data of artwork 1 of t
            end tell
            set fh to open for access (POSIX file "\(url.path)") with write permission
            set eof fh to 0
            write d to fh
            close access fh
            return "OK|" & pstate
        on error errMsg number errNum
            return "ERR|" & errNum & "|" & errMsg
        end try
        """
        let reply = runScript(script)
        guard reply.output.hasPrefix("OK|") else {
            NSLog("Strata artwork: Music \(reply.output) \(reply.error)")
            return nil
        }
        let state = String(reply.output.dropFirst(3))
        return Candidate(source: .music, playing: state == "playing", remoteURL: nil)
    }

    /// Spotify gives a link to the cover image, not the bytes.
    private static func spotifyArtwork() -> Candidate? {
        let script = """
        try
            tell application "Spotify"
                set pstate to (player state as string)
                set u to artwork url of current track
                if u is missing value then return "NONE|" & pstate
                set us to u as text
                if us is "" then return "NONE|" & pstate
                return "OK|" & pstate & "|" & us
            end tell
        on error errMsg number errNum
            return "ERR|" & errNum & "|" & errMsg
        end try
        """
        let reply = runScript(script)
        if reply.output.hasPrefix("NONE|") {
            // No cover now: a playing ad still wins over a paused player's art.
            return String(reply.output.dropFirst(5)) == "playing"
                ? Candidate(source: .spotify, playing: true, remoteURL: nil)
                : nil
        }
        guard reply.output.hasPrefix("OK|") else {
            if !reply.output.isEmpty || !reply.error.isEmpty {
                NSLog("Strata artwork: Spotify \(reply.output) \(reply.error)")
            }
            return nil
        }
        let parts = reply.output.components(separatedBy: "|")
        guard parts.count >= 3, let remote = URL(string: parts[2]) else { return nil }
        return Candidate(source: .spotify, playing: parts[1] == "playing", remoteURL: remote)
    }

    private static func runScript(_ script: String) -> (output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            NSLog("Strata artwork: could not start osascript: \(error)")
            return ("", "")
        }
        let output = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: output, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errorText = String(data: errorOutput, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (text, errorText)
    }

    /// Downloads the Spotify cover image to `url`. Runs on a utility queue, so
    /// waiting here never freezes the picture.
    private static func download(_ remote: URL, to url: URL) -> Bool {
        var request = URLRequest(url: remote)
        request.timeoutInterval = 8
        let semaphore = DispatchSemaphore(value: 0)
        var saved = false
        URLSession.shared.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            guard let data, !data.isEmpty,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return }
            saved = (try? data.write(to: url, options: .atomic)) != nil
        }.resume()
        _ = semaphore.wait(timeout: .now() + 12)
        guard saved else {
            NSLog("Strata artwork: could not download Spotify cover \(remote.absoluteString)")
            return false
        }
        return true
    }

    // MARK: - Colors from the picture

    /// The colors of the art. Index 0 is a near-black base for the deep tone;
    /// after it come up to eight colors that are clearly different from each
    /// other, so each node of the mass can wear one of them.
    private static func stops(from image: NSImage) -> [SIMD4<Float>] {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0
        else { return [] }

        // 32 by 32 samples, twelve levels per channel: groups small enough that
        // two different colors of the cover stay apart.
        let side = 32
        let levels: Float = 12
        var buckets: [UInt32: (count: Int, r: Float, g: Float, b: Float)] = [:]
        for y in 0..<side {
            for x in 0..<side {
                let px = min(bitmap.pixelsWide - 1, bitmap.pixelsWide * x / side)
                let py = min(bitmap.pixelsHigh - 1, bitmap.pixelsHigh * y / side)
                guard let color = bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { continue }
                let r = Float(color.redComponent)
                let g = Float(color.greenComponent)
                let b = Float(color.blueComponent)
                let ir = UInt32(min(levels - 1, r * levels))
                let ig = UInt32(min(levels - 1, g * levels))
                let ib = UInt32(min(levels - 1, b * levels))
                let key = (ir << 8) | (ig << 4) | ib
                var bucket = buckets[key] ?? (0, 0, 0, 0)
                bucket.count += 1
                bucket.r += r
                bucket.g += g
                bucket.b += b
                buckets[key] = bucket
            }
        }
        guard !buckets.isEmpty else { return [] }

        let samples = Float(side * side)
        let ranked = buckets.values
            .sorted { $0.count > $1.count }
            .map { (color: SIMD3($0.r, $0.g, $0.b) / Float(max($0.count, 1)),
                    share: Float($0.count) / samples) }

        // A color must own a real part of the cover. Without this, the soft
        // edges of letters and logos come in as their own colors: a red cover
        // with cream text gave a salmon that turned the picture orange.
        var chosen = pick(from: ranked, count: 6, minDistance: 0.22, minShare: 0.015,
                          lumaRange: 0.05...0.82)
        // Most covers are dark or washed out. If that pass finds too few
        // colors, take what the cover has, even if it is quiet.
        if chosen.count < 2 {
            chosen = pick(from: ranked, count: 6, minDistance: 0.10, minShare: 0,
                          lumaRange: 0...1)
        }
        guard !chosen.isEmpty else { return [] }

        // Around the color wheel, so the mass still blends into a whole.
        let ramp = chosen.sorted { hue($0) < hue($1) }
        let darkest = ramp.min { luminance($0) < luminance($1) } ?? .zero
        // The base stays near black, so mini-LED mode keeps true black. The nodes
        // never use it.
        let colors = [darkest * 0.14] + ramp
        return colors.map { color in
            SIMD4(Palette.toLinear(color.x), Palette.toLinear(color.y), Palette.toLinear(color.z), 1)
        }
    }

    /// Picks colors that are far enough apart from each other and cover enough
    /// of the art, most common first.
    private static func pick(from ranked: [(color: SIMD3<Float>, share: Float)], count: Int,
                             minDistance: Float, minShare: Float,
                             lumaRange: ClosedRange<Float>) -> [SIMD3<Float>] {
        var chosen: [SIMD3<Float>] = []
        for item in ranked {
            guard item.share >= minShare else { continue }
            let color = usable(item.color)
            guard lumaRange.contains(luminance(color)) else { continue }
            if chosen.contains(where: { distance($0, color) < minDistance }) { continue }
            chosen.append(color)
            if chosen.count == count { break }
        }
        return chosen
    }

    /// The color as the cover has it. A very dark color gets a small lift, so
    /// its node can be seen; nothing else changes, so the picture matches the art.
    private static func usable(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let luma = luminance(color)
        guard luma < 0.09, luma > 0.0001 else { return color }
        return min(SIMD3(repeating: 1), color * (0.09 / luma))
    }

    private static func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = a - b
        return sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
    }

    /// Hue in turns, 0...6, so the colors can be put in wheel order.
    private static func hue(_ c: SIMD3<Float>) -> Float {
        let high = max(c.x, max(c.y, c.z))
        let low = min(c.x, min(c.y, c.z))
        let delta = high - low
        guard delta > 0.001 else { return 0 }
        var turn: Float
        if high == c.x {
            turn = (c.y - c.z) / delta
        } else if high == c.y {
            turn = 2 + (c.z - c.x) / delta
        } else {
            turn = 4 + (c.x - c.y) / delta
        }
        if turn < 0 { turn += 6 }
        return turn
    }

    private static func luminance(_ c: SIMD3<Float>) -> Float {
        0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
    }
}
