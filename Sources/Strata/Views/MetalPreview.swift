import AppKit
import MetalKit
import StrataCore
import SwiftUI

/// Live Metal preview of the Bloom wallpaper. It stops drawing when the window
/// is covered or paused, so the app costs next to nothing in the background.
struct MetalPreview: NSViewRepresentable {
    var uniforms: Uniforms
    var colors: [SIMD4<Float>]
    var animating: Bool
    /// Speed of the artwork. The palette loop runs on wall-clock time.
    var speed: Float
    /// Read the system audio levels each frame.
    var reactive: Bool = false
    var colorLoop: Bool
    var loopSeconds: Double
    var paletteIndex: Int
    var cornerRadius: CGFloat = 0
    var onTime: (Float) -> Void = { _ in }
    /// Reports whether the preview draws now, so the audio tap can follow it.
    var onActive: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTime: onTime, onActive: onActive)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = PreviewView(frame: .zero, device: RenderEngine.shared?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.autoResizeDrawable = false
        view.preferredFramesPerSecond = 24
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.delegate = context.coordinator

        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metalLayer.magnificationFilter = .linear
        }

        context.coordinator.attach(view)
        context.coordinator.update(uniforms: uniforms, colors: colors, animating: animating, speed: speed,
                                   reactive: reactive, colorLoop: colorLoop, loopSeconds: loopSeconds, paletteIndex: paletteIndex)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(uniforms: uniforms, colors: colors, animating: animating, speed: speed,
                                   reactive: reactive, colorLoop: colorLoop, loopSeconds: loopSeconds, paletteIndex: paletteIndex)
    }

    /// Draws below the panel resolution and lets the layer upscale: the artwork
    /// is a smooth gradient, so this is not visible and it cuts the pixel work.
    final class PreviewView: MTKView {
        private let quality: CGFloat = 0.7

        override func layout() {
            super.layout()
            let scale = (window?.backingScaleFactor ?? 2) * quality
            let size = CGSize(width: max((bounds.width * scale).rounded(), 1),
                              height: max((bounds.height * scale).rounded(), 1))
            if drawableSize != size {
                drawableSize = size
            }
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        private let engine = RenderEngine.shared
        private var target = Uniforms()
        private var targetColors: [SIMD4<Float>] = []
        private var liveColors: [SIMD4<Float>] = []
        private var animating = true
        private var speed: Float = 3
        private var reactive = false
        private var smoother = ReactionSmoother()
        private var lyricRenderer: LyricRenderer?
        private var colorLoop = false
        private var loopSeconds: Double = 45
        private var paletteIndex = 0
        private var time: Float = 0
        /// Wall-clock seconds, so the palette loop keeps its own pace.
        private var clock: Float = 0
        private var lastTick = CACurrentMediaTime()
        private var lastChange = CACurrentMediaTime()
        private var lastReport = CACurrentMediaTime()
        private weak var view: MTKView?
        private let onTime: (Float) -> Void
        private let onActive: (Bool) -> Void
        private var reportedActive: Bool?

        init(onTime: @escaping (Float) -> Void, onActive: @escaping (Bool) -> Void) {
            self.onTime = onTime
            self.onActive = onActive
        }

        /// Drawing needs a visible window and a running animation.
        private func reportActive() {
            let visible = view?.window?.occlusionState.contains(.visible) ?? false
            let active = animating && visible
            guard active != reportedActive else { return }
            reportedActive = active
            let handler = onActive
            DispatchQueue.main.async { handler(active) }
        }

        private var occlusionToken: NSObjectProtocol?

        func attach(_ view: MTKView) {
            self.view = view
            // A covered window stops its preview, so it costs nothing while the
            // user is working in another app.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, let window = view.window else { return }
                self.occlusionToken = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification,
                    object: window,
                    queue: .main
                ) { [weak self, weak view] _ in
                    guard let self, let view else { return }
                    let visible = window.occlusionState.contains(.visible)
                    if visible {
                        self.lastTick = CACurrentMediaTime()
                    }
                    view.isPaused = !visible
                    self.reportActive()
                }
                self.reportActive()
                // The window exists a moment after the view is made, and it may
                // never change occlusion after that, so ask again once.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.reportActive()
                }
            }
        }

        deinit {
            if let occlusionToken {
                NotificationCenter.default.removeObserver(occlusionToken)
            }
        }

        func update(uniforms: Uniforms, colors: [SIMD4<Float>], animating: Bool, speed: Float,
                    reactive: Bool, colorLoop: Bool, loopSeconds: Double, paletteIndex: Int) {
            let changed = uniforms != target || colors != targetColors
            if changed || animating != self.animating || colorLoop != self.colorLoop || paletteIndex != self.paletteIndex {
                lastChange = CACurrentMediaTime()
            }
            target = uniforms
            targetColors = colors
            self.animating = animating
            self.speed = speed
            self.reactive = reactive
            self.colorLoop = colorLoop
            self.loopSeconds = loopSeconds
            self.paletteIndex = paletteIndex
            if changed || animating, let view, view.isPaused {
                lastTick = CACurrentMediaTime()
                view.isPaused = false
            }
            reportActive()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            if let window = view.window, !window.occlusionState.contains(.visible) {
                return
            }
            reportActive()
            guard let engine,
                  let pass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let buffer = engine.commandQueue.makeCommandBuffer()
            else { return }

            let now = CACurrentMediaTime()
            let dt = Float(min(max(now - lastTick, 0), 0.1))
            lastTick = now

            if animating {
                time += dt * speed
                clock += dt
            }

            let blendAmount = 1 - exp(-dt * 11)
            let wantedColors = colorLoop
                ? PaletteCycle.colors(baseIndex: paletteIndex, looping: true, seconds: loopSeconds, time: clock)
                : targetColors
            liveColors = blend(liveColors, wantedColors, blendAmount)

            var live = target
            live.time = time
            // Drawable size drives both, so any window shape keeps the pattern
            // ratio correct.
            let surface = view.drawableSize
            live.resolution = SIMD2(Float(surface.width), Float(surface.height))
            if surface.height > 0 {
                live.aspect = Float(surface.width / surface.height)
            }
            if reactive {
                live.apply(smoother.update(SystemAudio.shared.reaction(), dt: dt))
            } else {
                smoother.reset()
            }

            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

            if lyricRenderer == nil {
                lyricRenderer = LyricRenderer(device: engine.device)
            }
            let lyricFrame = lyricRenderer?.frame(LyricBoard.shared.snapshot(), now: now) ?? LyricFrame()

            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            engine.encode(into: encoder,
                          uniforms: live,
                          colors: liveColors.isEmpty ? targetColors : liveColors,
                          lyrics: lyricFrame.uniforms,
                          lyricMask: lyricFrame.mask)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()

            if now - lastReport > 0.4 {
                lastReport = now
                let reported = time
                DispatchQueue.main.async { [onTime] in onTime(reported) }
            }

            // Sleep the loop once nothing is moving, so idle CPU stays near zero.
            if !animating, now - lastChange > 0.6 {
                DispatchQueue.main.async { view.isPaused = true }
            }
        }

        /// Fades one set of colors into the next. A palette has five colors and
        /// album art up to nine, so a change of color source also fades: each
        /// color takes the one at the same place in the other set.
        private func blend(_ from: [SIMD4<Float>], _ to: [SIMD4<Float>], _ t: Float) -> [SIMD4<Float>] {
            guard !from.isEmpty, !to.isEmpty else { return to }
            return to.enumerated().map { index, next in
                let current = from[min(from.count - 1, index * from.count / to.count)]
                return SIMD4(current.x + (next.x - current.x) * t,
                             current.y + (next.y - current.y) * t,
                             current.z + (next.z - current.z) * t,
                             1)
            }
        }
    }
}

/// Makes the window behave like a native utility: transparent titlebar and a
/// content area that sits under the traffic lights.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.backgroundColor = .black
            window.minSize = NSSize(width: 880, height: 420)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
