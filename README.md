# Strata

A small macOS wallpaper player. One look, **Bloom**: a drifting colour mesh in
twelve palettes, with a colour loop and a reaction to the music you play.
SwiftUI for the window, Metal for the picture, all on this Mac, never online.

## Build and run

```sh
./build.sh        # build/Strata.app
./build.sh run    # build, then open
```

Xcode is needed for the Metal toolchain and the icon compiler.

## Using it

Strata lives in the menu bar, as the two mountains. The menu has every switch:
play or pause, music reaction, album colours, the colour loop, the palettes, the
Bloom view, the desktop wallpaper, Show Player and Quit.

| Key | Does |
| --- | --- |
| Space | play or pause |
| ⌘⇧M | react to the music |
| ⌘⇧A | album colours, or your palette |
| ⌘⇧L | colour loop |
| ⌘⇧B | Blob or Wide |
| ⌘⇧D | draw on the desktop |
| ⌘→ ⌘← | next or previous palette |

- Click a palette dot to choose it. The first dot holds the album colours of the
  playing track.
- **Blob** is one mass in the middle of the frame. **Wide** lets the mesh fill it.
- The desktop wallpaper is a window above the desktop picture, one per screen.
  Start it at login with `open build/Strata.app --args --desktop`.

## Music

The wallpaper reads the system audio mix, so Apple Music, a browser or any app
works. The sound is only measured: never recorded, never sent. The first time,
macOS asks for **System Audio Recording** permission.

- Beats come from three bands: low, middle and high.
- A beat swells the mass; loudness lifts the glow.
- With Apple Music, the album art colours the picture, one colour per node.
  ⌘⇧A goes back to your palette.

The tap runs only while the picture draws. A covered window, a paused preview, a
locked screen or a sleeping display turns it off.

## What it costs

24 fps. The preview draws at 70% of the window pixels and the desktop at 45% of
the panel, then upscales. Nothing draws while the window is covered. Deep black
is always on, so a mini-LED panel can switch those pixels off.

## Layout

```
Sources/StrataCore   palettes, colour loop, settings, renderer, shader
Sources/Strata       app model, desktop wallpaper, audio tap, menu bar, views
Support              Info.plist and the app icon
```

The app icon is an Icon Composer document, `Support/AppIcon.icon`. `build.sh`
compiles it with `actool` into `Assets.car`, and `CFBundleIconName` names it.
It needs macOS 26 or later to draw.
