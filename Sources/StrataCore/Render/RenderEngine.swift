import Foundation
import Metal

/// Owns the Metal device, queue and pipeline. Safe to use from any thread:
/// all members are immutable after init, and Metal objects are thread-safe.
public final class RenderEngine: @unchecked Sendable {
    public static let shared: RenderEngine? = RenderEngine()

    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let pipeline: MTLRenderPipelineState
    /// A black 1 by 1 texture, bound when there are no lyric words to draw.
    public let emptyMask: MTLTexture?

    public init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue()
        else { return nil }

        guard let library = RenderEngine.loadLibrary(device: device),
              let vertex = library.makeFunction(name: "strata_vertex"),
              let fragment = library.makeFunction(name: "strata_fragment")
        else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Strata wallpaper"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        do {
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Strata: pipeline creation failed: \(error)")
            return nil
        }

        let maskDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        maskDescriptor.usage = .shaderRead
        maskDescriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let mask = device.makeTexture(descriptor: maskDescriptor) else { return nil }
        var zero: UInt8 = 0
        withUnsafeBytes(of: &zero) { raw in
            if let base = raw.baseAddress {
                mask.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                             withBytes: base, bytesPerRow: 1)
            }
        }
        emptyMask = mask
        self.device = device
        self.commandQueue = queue
    }

    /// Loads the precompiled shader library when it is available, and otherwise
    /// compiles the `.metal` source that ships inside the resource bundle. The
    /// fallback keeps `swift run` working without the Xcode Metal toolchain.
    private static func loadLibrary(device: MTLDevice) -> MTLLibrary? {
        var candidates: [URL] = []
        if let bundled = Bundle.main.url(forResource: "default", withExtension: "metallib") {
            candidates.append(bundled)
        }
        if let env = ProcessInfo.processInfo.environment["STRATA_METALLIB"] {
            candidates.append(URL(fileURLWithPath: env))
        }
        let executableDir = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
        candidates.append(executableDir.appendingPathComponent("default.metallib"))

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let library = try? device.makeLibrary(URL: url) {
                return library
            }
        }

        return compileSourceLibrary(device: device)
    }

    private static func compileSourceLibrary(device: MTLDevice) -> MTLLibrary? {
        var sources: [URL] = []
        if let env = ProcessInfo.processInfo.environment["STRATA_SHADER_SOURCE"] {
            sources.append(URL(fileURLWithPath: env))
        }
        if let bundled = Bundle.main.url(forResource: "Strata", withExtension: "metal") {
            sources.append(bundled)
        }
        #if SWIFT_PACKAGE
        if let moduleURL = Bundle.module.url(forResource: "Strata", withExtension: "metal") {
            sources.append(moduleURL)
        }
        #endif

        for url in sources {
            guard let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if let library = try? device.makeLibrary(source: source, options: nil) {
                return library
            }
            NSLog("Strata: could not compile shader source at \(url.path)")
        }
        return nil
    }

    // MARK: - Encoding

    public func encode(into encoder: MTLRenderCommandEncoder,
                       uniforms: Uniforms,
                       colors: [SIMD4<Float>],
                       lyrics: LyricUniforms = LyricUniforms(),
                       lyricMask: MTLTexture? = nil) {
        var uniformValue = uniforms
        var palette = colors
        if palette.count < 2 {
            palette = [SIMD4(0, 0, 0, 1), SIMD4(1, 1, 1, 1)]
        }
        // The shader reads as many colors as it is told about, so the count must
        // never pass the number that is actually here.
        uniformValue.colorCount = Int32(min(Int(uniformValue.colorCount), palette.count))

        var lyricValue = lyrics
        lyricValue.count = Int32(min(max(Int(lyricValue.count), 0), LyricUniforms.maxWords))

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniformValue,
                                 length: MemoryLayout<Uniforms>.stride,
                                 index: 0)
        palette.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                encoder.setFragmentBytes(base, length: raw.count, index: 1)
            }
        }
        encoder.setFragmentBytes(&lyricValue,
                                 length: MemoryLayout<LyricUniforms>.stride,
                                 index: 2)
        encoder.setFragmentTexture(lyricMask ?? emptyMask, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
