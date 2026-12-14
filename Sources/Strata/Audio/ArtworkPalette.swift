import AppKit
import Foundation
import StrataCore
import simd

/// Colours taken from the artwork of the track Apple Music is playing.
///
/// The app asks Music for the artwork only while the music reaction is on, and
/// only every few seconds. If Music is not running, nothing plays, the track has
/// no artwork, or the user refuses the Automation permission, the chosen palette
/// simply stays.
///
/// Music's scripting properties (name, artist, persistent ID) answer with errors
/// for some streaming tracks, so the artwork bytes are the track key: the app
/// compares the file it gets with the file it had.
final class ArtworkPalette {
    static let shared = ArtworkPalette()

    /// Called on the main thread when the colours change. Empty means "no art".
    var onChange: (([SIMD4<Float>]) -> Void)?

    private(set) var colors: [SIMD4<Float>] = []
    private var timer: Timer?
    private var busy = false
    private var lastHash = 0
    private let artworkURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("strata-artwork.img")

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        lastHash = 0
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        busy = false
        lastHash = 0
        if !colors.isEmpty {
            colors = []
            onChange?([])
        }
    }

    // MARK: - Read the artwork

    private func refresh() {
        guard !busy else { return }
        busy = true
        let url = artworkURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let written = ArtworkPalette.writeArtwork(to: url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.consume(written: written, url: url)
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
        // Two is enough: a cover of one colour still has its base and its colour.
        // Never keep the last track's colours when this cover gives too few.
        guard stops.count >= 2 else { return }
        NSLog("Strata artwork: \(data.count) bytes, \(stops.count) stops")
        colors = stops
        onChange?(stops)
    }

    /// Asks Music for the artwork of the current track and writes the raw bytes
    /// to `url`. Runs out of process, so a slow answer never freezes the picture.
    private static func writeArtwork(to url: URL) -> Bool {
        // File work stays outside the tell block: inside it, Music is asked to
        // handle POSIX file and write, which fails.
        let script = """
        try
            tell application "Music"
                if not running then return "NOMUSIC"
                set t to current track
                set d to data of artwork 1 of t
            end tell
            set fh to open for access (POSIX file "\(url.path)") with write permission
            set eof fh to 0
            write d to fh
            close access fh
            return "OK"
        on error errMsg number errNum
            return "ERR " & errNum & " " & errMsg
        end try
        """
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
            return false
        }
        let output = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let result = String(data: output, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard result == "OK" else {
            let errorText = String(data: errorOutput, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            NSLog("Strata artwork: \(result) \(errorText)")
            return false
        }
        return true
    }

    // MARK: - Colours from the picture

    /// The colours of the art. Index 0 is a near-black base for the deep tone;
    /// after it come up to eight colours that are clearly different from each
    /// other, so each node of the mass can wear one of them.
    private static func stops(from image: NSImage) -> [SIMD4<Float>] {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0
        else { return [] }

        // 32 by 32 samples, twelve levels per channel: groups small enough that
        // two different colours of the cover stay apart.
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
            .map { (colour: SIMD3($0.r, $0.g, $0.b) / Float(max($0.count, 1)),
                    share: Float($0.count) / samples) }

        // A colour must own a real part of the cover. Without this, the soft
        // edges of letters and logos come in as their own colours: a red cover
        // with cream text gave a salmon that turned the picture orange.
        var chosen = pick(from: ranked, count: 6, minDistance: 0.22, minShare: 0.015,
                          lumaRange: 0.05...0.82)
        // Most covers are dark or washed out. If that pass finds too few
        // colours, take what the cover has, even if it is quiet.
        if chosen.count < 2 {
            chosen = pick(from: ranked, count: 6, minDistance: 0.10, minShare: 0,
                          lumaRange: 0...1)
        }
        guard !chosen.isEmpty else { return [] }

        // Around the colour wheel, so the mass still blends into a whole.
        let ramp = chosen.sorted { hue($0) < hue($1) }
        let darkest = ramp.min { luminance($0) < luminance($1) } ?? .zero
        // The base stays near black, so mini-LED mode keeps true black. The nodes
        // never use it.
        let colors = [darkest * 0.14] + ramp
        return colors.map { color in
            SIMD4(Palette.toLinear(color.x), Palette.toLinear(color.y), Palette.toLinear(color.z), 1)
        }
    }

    /// Picks colours that are far enough apart from each other and cover enough
    /// of the art, most common first.
    private static func pick(from ranked: [(colour: SIMD3<Float>, share: Float)], count: Int,
                             minDistance: Float, minShare: Float,
                             lumaRange: ClosedRange<Float>) -> [SIMD3<Float>] {
        var chosen: [SIMD3<Float>] = []
        for item in ranked {
            guard item.share >= minShare else { continue }
            let colour = usable(item.colour)
            guard lumaRange.contains(luminance(colour)) else { continue }
            if chosen.contains(where: { distance($0, colour) < minDistance }) { continue }
            chosen.append(colour)
            if chosen.count == count { break }
        }
        return chosen
    }

    /// The colour as the cover has it. A very dark colour gets a small lift, so
    /// its node can be seen; nothing else changes, so the picture matches the art.
    private static func usable(_ colour: SIMD3<Float>) -> SIMD3<Float> {
        let luma = luminance(colour)
        guard luma < 0.09, luma > 0.0001 else { return colour }
        return min(SIMD3(repeating: 1), colour * (0.09 / luma))
    }

    private static func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = a - b
        return sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
    }

    /// Hue in turns, 0...6, so the colours can be put in wheel order.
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
