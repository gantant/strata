import AppKit
import MetalKit
import StrataCore

/// Everything one desktop frame needs. The model pushes a fresh value when the
/// palette, the look or the loop changes.
struct DesktopFrame {
    var uniforms = Uniforms()
    var colors: [SIMD4<Float>] = []
    var colorLoop = true
    var loopSeconds: Double = 45
    var paletteIndex = 0
    var speed: Float = 3
    var reactive = false
}

/// Draws the wallpaper in a window that sits just above the desktop picture,
/// below the icons. One surface per screen.
///
/// Cost rules:
/// - 24 fps, drawn at 45% of the panel size and upscaled;
/// - the loop pauses when the windows are covered, the session is locked or the
///   displays sleep. The system posts an event for each of those, so nothing
///   wakes up to poll.
@MainActor
final class DesktopWallpaper {
    static let frameRate = 24
    private static let quality: CGFloat = 0.45

    private final class Surface {
        let window: NSWindow
        let view: MTKView
        let driver: Driver
        var occlusionToken: NSObjectProtocol?

        init(window: NSWindow, view: MTKView, driver: Driver) {
            self.window = window
            self.view = view
            self.driver = driver
        }
    }

    private final class Driver: NSObject, MTKViewDelegate {
        var frame = DesktopFrame()
        var time: Float = 0
        /// Wall-clock seconds, so the palette loop keeps its own pace.
        var clock: Float = 0
        /// 1 is fully shown, 0 is faded into black. Starts dark so the wallpaper
        /// fades in when it appears, and fades out before it pauses.
        private var veil: Float = 0
        var targetVeil: Float = 1
        var pauseWhenClear = false
        private let step: Float
        private var smoother = ReactionSmoother()
        private var reacting = false

        init(step: Float) {
            self.step = step
            super.init()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let engine = RenderEngine.shared,
                  let pass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let buffer = engine.commandQueue.makeCommandBuffer()
            else { return }

            time += step * frame.speed
            clock += step

            let follow = 1 - exp(-step / 0.13)
            veil += (targetVeil - veil) * follow
            if abs(targetVeil - veil) < 0.004 { veil = targetVeil }

            var uniforms = frame.uniforms
            uniforms.time = time
            uniforms.veil = veil
            uniforms.resolution = SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height))
            if view.drawableSize.height > 0 {
                uniforms.aspect = Float(view.drawableSize.width / view.drawableSize.height)
            }

            let colors = frame.colorLoop
                ? PaletteCycle.colors(baseIndex: frame.paletteIndex, looping: true,
                                      seconds: frame.loopSeconds, time: clock)
                : frame.colors

            if frame.reactive {
                reacting = true
                uniforms.apply(smoother.update(SystemAudio.shared.reaction(), dt: step))
            } else if reacting {
                reacting = false
                smoother.reset()
            }

            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            engine.encode(into: encoder, uniforms: uniforms, colors: colors)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()

            // Once the fade out reaches black, stop drawing until it is needed.
            if pauseWhenClear, targetVeil == 0, veil == 0 {
                view.isPaused = true
            }
        }
    }

    private(set) var isRunning = false
    /// Called when the wallpaper starts or stops drawing, so the audio tap can
    /// follow the picture.
    var onActiveChanged: ((Bool) -> Void)?
    private var isActive = false
    private var surfaces: [Surface] = []
    private weak var model: PlayerModel?
    private var sessionActive = true
    private var displaysAsleep = false
    private var observerTokens: [NSObjectProtocol] = []

    // MARK: - Control

    func start(model: PlayerModel) {
        stop()
        self.model = model
        rebuild(model: model)
        observeWorkspace()
        isRunning = !surfaces.isEmpty
        updatePauseState()
    }

    func stop() {
        for token in observerTokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        for surface in surfaces {
            discard(surface)
        }
        surfaces.removeAll()
        isRunning = false
        model = nil
        setActive(false)
    }

    private func discard(_ surface: Surface) {
        if let token = surface.occlusionToken {
            NotificationCenter.default.removeObserver(token)
            surface.occlusionToken = nil
        }
        surface.view.delegate = nil
        surface.view.isPaused = true
        surface.window.orderOut(nil)
        surface.window.contentView = nil
    }

    /// Push the current palette, loop and look to a running wallpaper.
    func refresh(model: PlayerModel) {
        guard isRunning else { return }
        let frame = makeFrame(model: model)
        for surface in surfaces {
            surface.driver.frame = frame
        }
    }

    private func makeFrame(model: PlayerModel) -> DesktopFrame {
        DesktopFrame(
            uniforms: model.uniforms(time: 0),
            colors: model.renderColors,
            colorLoop: model.renderLoop,
            loopSeconds: model.recipe.paletteLoopSeconds,
            paletteIndex: model.recipe.paletteIndex,
            speed: model.look.speed,
            reactive: model.recipe.audioReactive
        )
    }

    // MARK: - Surfaces

    private func rebuild(model: PlayerModel) {
        for surface in surfaces {
            discard(surface)
        }
        surfaces.removeAll()
        let frame = makeFrame(model: model)
        for screen in NSScreen.screens {
            if let surface = makeSurface(for: screen, frame: frame) {
                surfaces.append(surface)
            }
        }
    }

    private func makeSurface(for screen: NSScreen, frame: DesktopFrame) -> Surface? {
        guard let engine = RenderEngine.shared else { return nil }

        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        // One step above the desktop picture, below the desktop icons.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.setFrame(screen.frame, display: false)

        let view = MTKView(frame: CGRect(origin: .zero, size: screen.frame.size), device: engine.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.autoResizeDrawable = false
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = Self.frameRate
        view.autoresizingMask = [.width, .height]
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        let backing = screen.backingScaleFactor * Self.quality
        view.drawableSize = CGSize(
            width: (screen.frame.width * backing).rounded(),
            height: (screen.frame.height * backing).rounded()
        )
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metalLayer.magnificationFilter = .linear
        }

        let driver = Driver(step: Float(1 / Double(Self.frameRate)))
        driver.frame = frame
        view.delegate = driver
        view.isPaused = false

        window.contentView = view
        window.orderBack(nil)

        // The window itself says when it becomes covered or visible again.
        let surface = Surface(window: window, view: view, driver: driver)
        surface.occlusionToken = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePauseState() }
        }
        return surface
    }

    // MARK: - Power and visibility

    private func observeWorkspace() {
        let workspace = NSWorkspace.shared.notificationCenter
        observerTokens.append(workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.displaysAsleep = true
                self?.updatePauseState()
            }
        })
        observerTokens.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.displaysAsleep = false
                self?.updatePauseState()
            }
        })
        observerTokens.append(workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sessionActive = false
                self?.updatePauseState()
            }
        })
        observerTokens.append(workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sessionActive = true
                self?.updatePauseState()
            }
        })
        observerTokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, let model = self.model else { return }
                self.rebuild(model: model)
                self.updatePauseState()
            }
        })
    }

    private func updatePauseState() {
        guard isRunning else {
            setActive(false)
            return
        }
        let covered = !surfaces.contains { $0.window.occlusionState.contains(.visible) }
        let paused = covered || !sessionActive || displaysAsleep
        for surface in surfaces {
            surface.driver.targetVeil = paused ? 0 : 1
            surface.driver.pauseWhenClear = paused
            if !paused {
                surface.view.isPaused = false
            }
        }
        setActive(!paused)
    }

    private func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        let handler = onActiveChanged
        DispatchQueue.main.async { handler?(active) }
    }
}
