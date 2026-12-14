import AppKit
import StrataCore
import SwiftUI

/// The app has no Dock behaviour of its own beyond the window; the delegate only
/// reads the launch flag that starts the live desktop wallpaper.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            if CommandLine.arguments.contains("--desktop") {
                PlayerModel.shared.setDesktopLive(true)
            }
            if CommandLine.arguments.contains("--music") {
                PlayerModel.shared.recipe.audioReactive = true
            }
            // Strata starts in the menu bar only. The window is made here and
            // stays ready, so Show Player brings it back in one step.
            DispatchQueue.main.async {
                for window in NSApp.windows where window.canBecomeMain {
                    window.orderOut(nil)
                }
            }
        }
    }
}

@main
struct StrataApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = PlayerModel.shared

    var body: some Scene {
        Window("Strata", id: "player") {
            PlayerView()
                .environment(model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 640)
        .windowResizability(.contentMinSize)
        .commands { PlayerCommands(model: model) }

        // The app lives in the menu bar: no Dock icon, and the menu is there when
        // the window is closed.
        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            MenuBarIcon()
        }
        .menuBarExtraStyle(.menu)
    }
}

struct PlayerCommands: Commands {
    let model: PlayerModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .saveItem) {}

        CommandMenu("Playback") {
            Button(model.isPlaying ? "Pause" : "Play") { model.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
            Button(model.isLooping ? "Colour Loop ✓" : "Colour Loop") {
                model.recipe.paletteLoop.toggle()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            Button(model.audioReactive ? "React to Music ✓" : "React to Music") {
                model.toggleAudioReactive()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            Button(model.useArtworkColors ? "Album Colours ✓" : "Album Colours") {
                model.toggleColorSource()
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            Button(model.bloomFocus ? "Bloom View: Blob ✓" : "Bloom View: Blob") {
                model.toggleBloomFocus()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            Divider()
            Button(model.desktopLive ? "Live Desktop Wallpaper ✓" : "Live Desktop Wallpaper") {
                model.setDesktopLive(!model.desktopLive)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            Divider()
            Button("Next Palette") { model.step(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Previous Palette") { model.step(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: .command)
        }
    }
}
