import AppKit
import CoreText
import Metal
import QuartzCore
import StrataCore
import simd

/// One frame of the lyric overlay for the renderer.
struct LyricFrame {
    var uniforms = LyricUniforms()
    var mask: MTLTexture?
}

/// Rasterizes the current phrase into a grayscale text mask with a rounded
/// font, and turns the arrival time of each word into the values the shader
/// uses to carve it out of the blob.
///
/// One instance belongs to one drawing view: the preview window or a desktop
/// screen. It reads the shared snapshot, so every view shows the same words.
final class LyricRenderer {
    static let textureWidth = 1280
    static let textureHeight = 400
    private static let revealSeconds: TimeInterval = 0.34
    private static let swapSeconds: TimeInterval = 0.24
    private static let wordStagger: TimeInterval = 0.09
    private static let sideMargin: CGFloat = 64
    private static let lineGap: CGFloat = 8

    private struct Placed {
        var rect: SIMD4<Float>
        var revealStart: TimeInterval
    }

    private let device: MTLDevice
    private var mask: MTLTexture?
    private var shownGeneration = -1
    private var shownWords: [String] = []
    private var placed: [Placed] = []
    private var pending: LyricSnapshot?
    private var fadeStart: TimeInterval?

    init(device: MTLDevice) {
        self.device = device
    }

    /// Advance one frame. `now` uses the same clock as the word birth times
    /// (`CACurrentMediaTime`).
    func frame(_ snapshot: LyricSnapshot, now: TimeInterval) -> LyricFrame {
        if snapshot.generation != shownGeneration {
            if mask == nil || placed.isEmpty {
                adopt(snapshot, now: now)
            } else if pending == nil {
                pending = snapshot
                fadeStart = now
            } else {
                pending = snapshot
            }
        } else if fadeStart == nil, !snapshot.timed, !snapshot.words.isEmpty,
                  snapshot.words.map(\.text) != shownWords {
            refresh(snapshot, now: now)
        }

        var alpha: Float = 1
        if let start = fadeStart {
            let progress = (now - start) / Self.swapSeconds
            if progress >= 1, let target = pending {
                adopt(target, now: now)
                fadeStart = nil
                pending = nil
            } else {
                alpha = Float(max(0, 1 - progress))
            }
        }

        var lyrics = LyricUniforms()
        let count = min(placed.count, LyricUniforms.maxWords)
        for index in 0..<count {
            let item = placed[index]
            let t = min(max((now - item.revealStart) / Self.revealSeconds, 0), 1)
            let eased = t * t * (3 - 2 * t)
            lyrics.setWord(index, rect: item.rect, reveal: Float(eased), alpha: alpha)
        }
        lyrics.count = Int32(count)
        return LyricFrame(uniforms: lyrics, mask: count > 0 ? mask : nil)
    }

    // MARK: - Phrase changes

    /// Show a new phrase at once: every word starts to carve in, one after
    /// another, with the first word at `now`.
    private func adopt(_ snapshot: LyricSnapshot, now: TimeInterval) {
        shownGeneration = snapshot.generation
        shownWords = snapshot.words.map(\.text)
        guard !snapshot.words.isEmpty, ensureMask(), let rects = rasterize(shownWords) else {
            placed = []
            return
        }
        var next: [Placed] = []
        let count = min(rects.count, snapshot.words.count)
        for index in 0..<count {
            // Synced lines carry the exact clock time of each word; live speech
            // words arrive in small bursts, so they are spaced a little apart.
            let start = snapshot.timed
                ? snapshot.words[index].birth
                : now + Double(index) * Self.wordStagger
            next.append(Placed(rect: rects[index], revealStart: start))
        }
        placed = next
    }

    /// The same phrase gained a word, or its last word changed. Earlier words
    /// keep their carving progress; a new word starts now.
    private func refresh(_ snapshot: LyricSnapshot, now: TimeInterval) {
        guard !snapshot.timed else { return }
        let texts = snapshot.words.map(\.text)
        guard ensureMask(), let rects = rasterize(texts) else {
            placed = []
            shownWords = texts
            return
        }
        let fromEmpty = placed.isEmpty
        var next: [Placed] = []
        var latestStart: TimeInterval = 0
        let count = min(rects.count, snapshot.words.count)
        for index in 0..<count {
            let word = snapshot.words[index]
            let start: TimeInterval
            if fromEmpty {
                start = now + Double(index) * Self.wordStagger
            } else if index < placed.count, index < shownWords.count,
                      shownWords[index] == word.text || index == placed.count - 1 {
                start = placed[index].revealStart
            } else {
                start = max(now, max(word.birth, latestStart + Self.wordStagger))
            }
            next.append(Placed(rect: rects[index], revealStart: start))
            latestStart = max(latestStart, start)
        }
        placed = next
        shownWords = texts
        shownGeneration = snapshot.generation
    }

    // MARK: - Text mask

    private func ensureMask() -> Bool {
        if mask != nil { return true }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: Self.textureWidth, height: Self.textureHeight, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        mask = device.makeTexture(descriptor: descriptor)
        return mask != nil
    }

    private struct MeasuredWord {
        var index: Int
        var text: String
        var line: CTLine
        var width: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
    }

    private struct PhraseLayout {
        var lines: [[MeasuredWord]]
        var space: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
        var lineHeight: CGFloat
    }

    /// Lays the words out in up to two centered lines, with the largest rounded
    /// font that fits, and returns each word's box in texture coordinates
    /// (x0, x1, y0, y1), origin at the top left.
    private func rasterize(_ words: [String]) -> [SIMD4<Float>]? {
        guard let mask, !words.isEmpty else { return nil }
        let width = CGFloat(Self.textureWidth)
        let height = CGFloat(Self.textureHeight)
        let maxWidth = width - 2 * Self.sideMargin

        var size: CGFloat = 112
        var chosen: PhraseLayout?
        while size >= 34 {
            if let attempt = layout(words, size: size, maxWidth: maxWidth) {
                chosen = attempt
                break
            }
            size *= 0.88
        }
        guard let phrase = chosen else { return nil }

        guard let context = CGContext(data: nil, width: Self.textureWidth, height: Self.textureHeight,
                                      bitsPerComponent: 8, bytesPerRow: Self.textureWidth,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setShouldAntialias(true)
        context.setAllowsAntialiasing(true)
        context.setShouldSmoothFonts(false)
        context.setAllowsFontSmoothing(false)
        context.textMatrix = .identity

        let blockHeight = CGFloat(phrase.lines.count) * phrase.lineHeight
        let top = (height - blockHeight) / 2
        var rects = [SIMD4<Float>](repeating: SIMD4<Float>(0, 0, 0, 0), count: words.count)

        for (lineIndex, line) in phrase.lines.enumerated() {
            let wordsWidth = line.reduce(CGFloat(0)) { $0 + $1.width }
            let gaps = phrase.space * CGFloat(max(line.count - 1, 0))
            var x = (width - (wordsWidth + gaps)) / 2
            let baselineTop = top + CGFloat(lineIndex) * phrase.lineHeight + phrase.ascent
            for item in line {
                context.textPosition = CGPoint(x: x, y: height - baselineTop)
                CTLineDraw(item.line, context)
                let padX: CGFloat = 8
                let padY: CGFloat = 8
                let x0 = max(0, (x - padX) / width)
                let x1 = min(1, (x + item.width + padX) / width)
                let y0 = max(0, (baselineTop - phrase.ascent - padY) / height)
                let y1 = min(1, (baselineTop + phrase.descent + padY) / height)
                rects[item.index] = SIMD4<Float>(Float(x0), Float(x1), Float(y0), Float(y1))
                x += item.width + phrase.space
            }
        }

        if let data = context.data {
            mask.replace(region: MTLRegionMake2D(0, 0, Self.textureWidth, Self.textureHeight),
                         mipmapLevel: 0, withBytes: data, bytesPerRow: Self.textureWidth)
        }
        return rects
    }

    private func layout(_ words: [String], size: CGFloat, maxWidth: CGFloat) -> PhraseLayout? {
        let font = LyricRenderer.roundedFont(size)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            colorKey: CGColor(gray: 1, alpha: 1),
        ]
        func measure(_ text: String) -> (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat)? {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            return (line, width, ascent, descent)
        }
        guard let space = measure(" ")?.width else { return nil }
        let spaceWidth = max(space, size * 0.22)

        var lines: [[MeasuredWord]] = [[]]
        var lineWidth: CGFloat = 0
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        for (index, word) in words.enumerated() {
            guard let m = measure(word) else { return nil }
            if m.width > maxWidth { return nil }
            let extra = lines[lines.count - 1].isEmpty ? CGFloat(0) : spaceWidth
            if !lines[lines.count - 1].isEmpty, lineWidth + extra + m.width > maxWidth {
                if lines.count == 2 { return nil }
                lines.append([])
                lineWidth = 0
            }
            let add = lines[lines.count - 1].isEmpty ? CGFloat(0) : spaceWidth
            lines[lines.count - 1].append(MeasuredWord(index: index, text: word, line: m.line,
                                                       width: m.width, ascent: m.ascent, descent: m.descent))
            lineWidth += add + m.width
            ascent = max(ascent, m.ascent)
            descent = max(descent, m.descent)
        }
        guard lines.allSatisfy({ !$0.isEmpty }) else { return nil }
        let lineHeight = ascent + descent + Self.lineGap
        return PhraseLayout(lines: lines, space: spaceWidth, ascent: ascent,
                            descent: descent, lineHeight: lineHeight)
    }

    private static func roundedFont(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .heavy)
        if let descriptor = base.fontDescriptor.withDesign(.rounded),
           let rounded = NSFont(descriptor: descriptor, size: size) {
            return rounded
        }
        return base
    }
}
