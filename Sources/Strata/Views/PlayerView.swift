import StrataCore
import SwiftUI

/// The whole app: the Bloom wallpaper, with a small player bar for play/pause,
/// the palette, the Bloom view, the colour loop and the live desktop.
struct PlayerView: View {
    @Environment(PlayerModel.self) private var model

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if RenderEngine.shared != nil {
                MetalPreview(
                    uniforms: model.uniforms(time: 0),
                    colors: model.renderColors,
                    animating: model.isPlaying,
                    speed: model.look.speed,
                    reactive: model.audioReactive,
                    colorLoop: model.renderLoop,
                    loopSeconds: model.recipe.paletteLoopSeconds,
                    paletteIndex: model.recipe.paletteIndex,
                    onTime: { model.previewTime = $0 },
                    onActive: { model.previewActive = $0 }
                )
                .ignoresSafeArea()
            } else {
                Text("Metal is not available on this Mac.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            VStack {
                Spacer()
                if let message = model.audioMessage {
                    Text(message)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.5)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }

                PlayerBar()
                    .padding(16)
            }
        }
        .frame(minWidth: 880, minHeight: 420)
        .background(WindowConfigurator())
    }
}

// MARK: - Player bar

private struct PlayerBar: View {
    @Environment(PlayerModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 12) {
            Button {
                model.togglePlay()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.92))
            .help(model.isPlaying ? "Pause (Space)" : "Play (Space)")

            HStack(spacing: 6) {
                // The album colours sit first, so the palette and the album are
                // one row: click either one and it takes over.
                if model.albumColorsAvailable {
                    Button {
                        model.useAlbumColors()
                    } label: {
                        Circle()
                            .fill(albumGradient)
                            .frame(width: 17, height: 17)
                            .overlay(
                                Circle().strokeBorder(
                                    model.albumColorsActive
                                        ? Color.white.opacity(0.95)
                                        : Color.white.opacity(0.20),
                                    lineWidth: model.albumColorsActive ? 2 : 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Colours from the album art (⌘⇧A)")
                    .accessibilityLabel("Album art colours")
                }

                ForEach(Palette.all) { palette in
                    let active = palette.id == model.recipe.paletteIndex && !model.albumColorsActive
                    Button {
                        model.select(palette: palette.id)
                    } label: {
                        Circle()
                            .fill(palette.displayGradient)
                            .frame(width: 17, height: 17)
                            .overlay(
                                Circle().strokeBorder(
                                    active ? Color.white.opacity(0.95) : Color.white.opacity(0.20),
                                    lineWidth: active ? 2 : 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(palette.name)
                    .accessibilityLabel("\(palette.name) palette")
                }
            }

            Spacer(minLength: 10)

            Picker("Bloom view", selection: $model.recipe.bloomFocus) {
                Text("Blob").tag(true)
                Text("Wide").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 104)
            .help("Blob: one large mass in the middle of the frame. Wide: the colour mesh fills it")

            Toggle("Colour Loop", isOn: $model.recipe.paletteLoop)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize()
                .help("Fade through every palette, in order (⌘⇧L)")

            if model.recipe.paletteLoop {
                Slider(value: $model.recipe.paletteLoopSeconds, in: 15...180)
                    .controlSize(.mini)
                    .frame(width: 84)
                    .help("Seconds on each palette")
                Text("\(Int(model.recipe.paletteLoopSeconds)) s")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
                    .monospacedDigit()
                    .frame(width: 32, alignment: .leading)
            }

            Button {
                model.toggleAudioReactive()
            } label: {
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(model.audioReactive ? 0.26 : 0.12)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.92))
            .help(model.audioReactive
                  ? "The wallpaper reacts to your music (⌘⇧M)"
                  : "React to the music from Apple Music or any app (⌘⇧M)")

            Button {
                model.setDesktopLive(!model.desktopLive)
            } label: {
                Image(systemName: model.desktopLive ? "display.fill" : "display")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(model.desktopLive ? 0.26 : 0.12)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.92))
            .help(model.desktopLive ? "Wallpaper is on the desktop (⌘⇧D)" : "Draw the wallpaper on the desktop (⌘⇧D)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        // A flat translucent fill, not a material: a backdrop blur over a live
        // Metal layer has to re-blur every frame and costs far too much.
        .background(
            Capsule(style: .continuous).fill(Color.black.opacity(0.42))
        )
        .overlay(
            Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
    }

    /// The album's own colours, for the swatch that shows them. The near-black
    /// base stays out of it.
    private var albumGradient: LinearGradient {
        let stops = model.artworkColors.count > 2
            ? Array(model.artworkColors.dropFirst())
            : model.artworkColors
        let colors = stops.isEmpty ? [Color.white.opacity(0.5)] : stops.map(Palette.displayColor)
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - Palette colours for SwiftUI chrome

extension Palette {
    var displayGradient: LinearGradient {
        LinearGradient(
            colors: sRGB.map {
                Color(.sRGB, red: Double($0.x), green: Double($0.y), blue: Double($0.z), opacity: 1)
            },
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// A linear-light colour from the renderer, shown in the window.
    static func displayColor(_ c: SIMD4<Float>) -> Color {
        Color(.sRGB,
              red: Double(Palette.toSRGB(c.x)),
              green: Double(Palette.toSRGB(c.y)),
              blue: Double(Palette.toSRGB(c.z)),
              opacity: 1)
    }
}
