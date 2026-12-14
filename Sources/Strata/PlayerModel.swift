import Foundation
import Observation
import StrataCore

/// The whole app state: the palette, the colour loop, the Bloom view and whether
/// the artwork plays or sits on the desktop.
@MainActor
@Observable
final class PlayerModel {
    static let shared = PlayerModel()

    var recipe: Recipe {
        didSet {
            guard recipe != oldValue else { return }
            save()
            desktop.refresh(model: self)
            updateAudioDemand()
        }
    }
    var isPlaying = true
    /// True while the window draws the picture.
    var previewActive = false {
        didSet { if previewActive != oldValue { updateAudioDemand() } }
    }
    /// True while the desktop wallpaper draws.
    var desktopActive = false {
        didSet { if desktopActive != oldValue { updateAudioDemand() } }
    }
    var desktopLive = false
    var previewTime: Float = 0
    var audioMessage: String?
    private(set) var audioRunning = false
    /// Colours from the playing album art, when Music gives them.
    var artworkColors: [SIMD4<Float>] = []

    let desktop = DesktopWallpaper()

    private let defaults = UserDefaults.standard
    private static let storageKey = "strata.player.v1"

    init() {
        recipe = PlayerModel.load(from: UserDefaults.standard)
        desktop.onActiveChanged = { [weak self] active in
            self?.desktopActive = active
        }
        updateAudioDemand()
    }

    // MARK: - Derived

    var palette: Palette { recipe.palette }
    var paletteColors: [SIMD4<Float>] { recipe.palette.colors }
    var isLooping: Bool { recipe.paletteLoop }
    var holdSeconds: Double { recipe.paletteLoopSeconds }
    var bloomFocus: Bool { recipe.bloomFocus }
    var look: Look { recipe.bloomFocus ? .focused : .wide }
    var audioReactive: Bool { recipe.audioReactive }
    var useArtworkColors: Bool { recipe.useArtworkColors }

    /// True while Music plays and the album art has colours to offer: the choice
    /// between the palette and the album is only worth showing then.
    var albumColorsAvailable: Bool { !artworkColors.isEmpty }
    /// True while the album colours are the ones on screen.
    var albumColorsActive: Bool { recipe.useArtworkColors && albumColorsAvailable }

    /// Colours on screen now: the album art wins while the user asked for it.
    var renderColors: [SIMD4<Float>] { albumColorsActive ? artworkColors : paletteColors }
    /// The colour loop runs only while no album art is in use.
    var renderLoop: Bool { recipe.paletteLoop && !albumColorsActive }

    func uniforms(time: Float) -> Uniforms {
        Uniforms(time: time, colorCount: renderColors.count, look: look,
                 nodeMode: albumColorsActive)
    }

    // MARK: - Actions

    func togglePlay() { isPlaying.toggle() }

    func toggleBloomFocus() { recipe.bloomFocus.toggle() }

    func toggleAudioReactive() { recipe.audioReactive.toggle() }

    /// Keep the chosen palette while the music still moves the picture.
    func useMyPalette() { recipe.useArtworkColors = false }

    /// Take the colours from the album art again.
    func useAlbumColors() { recipe.useArtworkColors = true }

    func toggleColorSource() {
        recipe.useArtworkColors.toggle()
    }

    /// Runs the audio tap only when the toggle is on and something draws the
    /// picture. A covered window, a paused view, a locked screen or a screen that
    /// sleeps all leave the tap off, so an idle app costs nothing. A refused
    /// permission turns the toggle back off and says why.
    private func updateAudioDemand() {
        defer {
            NSLog("Strata audio: tap \(SystemAudio.shared.isRunning ? "on" : "off"), preview \(previewActive), desktop \(desktopActive)")
        }
        guard recipe.audioReactive else {
            if SystemAudio.shared.isRunning { SystemAudio.shared.stop() }
            audioRunning = false
            audioMessage = nil
            stopArtwork()
            return
        }

        guard previewActive || desktopActive else {
            SystemAudio.shared.stop()
            audioRunning = false
            stopArtwork()
            return
        }

        guard !SystemAudio.shared.isRunning else { return }
        if SystemAudio.shared.start() {
            audioRunning = true
            audioMessage = nil
            startArtwork()
        } else {
            audioRunning = false
            audioMessage = SystemAudio.shared.lastError
            recipe.audioReactive = false
        }
    }

    // MARK: - Album art colours

    private func startArtwork() {
        // The mock audio flag must never ask Music for anything.
        guard !CommandLine.arguments.contains("--mock-audio") else { return }
        let palette = ArtworkPalette.shared
        palette.onChange = { [weak self] colors in
            guard let self else { return }
            self.artworkColors = colors
            self.desktop.refresh(model: self)
        }
        palette.start()
    }

    private func stopArtwork() {
        ArtworkPalette.shared.onChange = nil
        ArtworkPalette.shared.stop()
        artworkColors = []
    }

    /// Picking a palette is also a choice for it, so it wins over album colours.
    func select(palette id: Int) {
        recipe.paletteIndex = Palette.at(id).id
        recipe.useArtworkColors = false
    }

    func step(by delta: Int) {
        let count = Palette.all.count
        recipe.paletteIndex = (recipe.paletteIndex + delta % count + count) % count
        recipe.useArtworkColors = false
    }

    func setDesktopLive(_ live: Bool) {
        if live {
            desktop.start(model: self)
            desktopLive = desktop.isRunning
        } else {
            desktop.stop()
            desktopLive = false
            desktopActive = false
        }
        updateAudioDemand()
    }

    // MARK: - Persistence

    private static func load(from defaults: UserDefaults) -> Recipe {
        guard let data = defaults.data(forKey: storageKey),
              let recipe = try? JSONDecoder().decode(Recipe.self, from: data)
        else { return Recipe() }
        return recipe
    }

    private func save() {
        if let data = try? JSONEncoder().encode(recipe) {
            defaults.set(data, forKey: PlayerModel.storageKey)
        }
    }
}
