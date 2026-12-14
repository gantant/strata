import AppKit
import StrataCore
import SwiftUI

/// The whole app in the menu bar. The window is only one way to use Strata now:
/// the item stays there when the window is closed, so the wallpaper keeps
/// running and every switch is one click away.
///
/// Each item says what it does, and a checkmark shows the state. There is no
/// play control here: the wallpaper runs while the picture draws.
struct MenuBarContent: View {
    @Environment(PlayerModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model

        Toggle("React to Music", isOn: $model.recipe.audioReactive)
        Toggle("Use Album Art Colors", isOn: $model.recipe.useArtworkColors)
        Toggle("Fade Through Colors", isOn: $model.recipe.paletteLoop)

        Divider()

        Picker("Shape", selection: $model.recipe.bloomFocus) {
            Text("Blob — one mass in the middle").tag(true)
            Text("Fullscreen — mesh fills the frame").tag(false)
        }

        Picker("Palette", selection: paletteChoice) {
            ForEach(Palette.all) { palette in
                Text(palette.name).tag(palette.id)
            }
        }

        Divider()

        Toggle("Use as Desktop Wallpaper", isOn: desktopChoice)

        Divider()

        if windowIsOpen {
            Button("Hide Player Window") { hidePlayer() }
        } else {
            Button("Open Player Window") { showPlayer() }
        }

        Button("Quit Strata") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// A palette click is also a choice for it, so it wins over album colors.
    private var paletteChoice: Binding<Int> {
        Binding(
            get: { model.recipe.paletteIndex },
            set: { model.select(palette: $0) }
        )
    }

    /// The desktop needs the model to start and stop its windows.
    private var desktopChoice: Binding<Bool> {
        Binding(
            get: { model.desktopLive },
            set: { model.setDesktopLive($0) }
        )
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

/// The menu bar image: the two mountains. A system symbol follows the menu bar
/// color on its own, light or dark.
struct MenuBarIcon: View {
    var body: some View {
        Image(systemName: "mountain.2.fill")
    }
}
