import AppKit
import StrataCore
import SwiftUI

/// The whole app in the menu bar. The window is only one way to use Strata now:
/// the item stays there when the window is closed, so the wallpaper keeps
/// running and every switch is one click away.
struct MenuBarContent: View {
    @Environment(PlayerModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.isPlaying ? "Pause" : "Play") { model.togglePlay() }

        Divider()

        Button(model.audioReactive ? "React to Music ✓" : "React to Music") {
            model.toggleAudioReactive()
        }
        Button(model.useArtworkColors ? "Album Colours ✓" : "Album Colours") {
            model.toggleColorSource()
        }

        Divider()

        Button(model.isLooping ? "Colour Loop ✓" : "Colour Loop") {
            model.recipe.paletteLoop.toggle()
        }

        Menu("Palette") {
            ForEach(Palette.all) { palette in
                Button {
                    model.select(palette: palette.id)
                } label: {
                    Text(palette.id == model.recipe.paletteIndex ? "✓ \(palette.name)" : palette.name)
                }
            }
        }

        Button(model.bloomFocus ? "Bloom View: Blob ✓" : "Bloom View: Blob") {
            model.toggleBloomFocus()
        }

        Divider()

        Button(model.desktopLive ? "Live Desktop Wallpaper ✓" : "Live Desktop Wallpaper") {
            model.setDesktopLive(!model.desktopLive)
        }

        Divider()

        if windowIsOpen {
            Button("Hide Player") { hidePlayer() }
        } else {
            Button("Show Player") { showPlayer() }
        }

        Button("Quit Strata") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// The player window, without counting the desktop wallpaper surfaces.
    private var playerWindow: NSWindow? {
        NSApp.windows.first { $0.canBecomeMain }
    }

    private var windowIsOpen: Bool {
        playerWindow?.isVisible ?? false
    }

    private func showPlayer() {
        // The window starts hidden, so it usually still exists: order it back
        // instead of asking for a second one.
        if let window = playerWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "player")
        }
        // With no Dock icon the app must ask for the front itself.
        NSApp.activate(ignoringOtherApps: true)
    }

    private func hidePlayer() {
        playerWindow?.orderOut(nil)
    }
}

/// The menu bar image: the two mountains the app used before. A system symbol
/// follows the menu bar colour on its own, light or dark.
struct MenuBarIcon: View {
    var body: some View {
        Image(systemName: "mountain.2.fill")
    }
}
