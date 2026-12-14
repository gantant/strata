# Strata

A small macOS wallpaper player. One look — **Bloom**, a slowly drifting gradient
mesh — in twelve palettes, with a colour loop that fades from one palette to the
next. SwiftUI for the window, Metal for the artwork, all rendered on this Mac.

## Build and run

```sh
./build.sh        # build/Strata.app
./build.sh run    # build, then open
```

Xcode is needed for the Metal toolchain. Without it the app still runs: the
renderer compiles the bundled `Strata.metal` at launch.

The app icon is built from an Icon Composer document. To make it again, run the
tool, then rebuild the `.icns`:

```sh
swift Tools/make-icon.swift "path/to/App.icon" /tmp/icon-1024.png
```

## Using it

- **Space** plays or pauses. A paused preview stops drawing.
- Click a colour dot to choose the palette. While Music plays, a dot in front of
  the palettes shows the colours of the album art; click it to take the album
  colours, or click a palette dot to go back to your palette (⌘⇧A toggles).
- **Colour Loop** (⌘⇧L) holds each palette, then fades into the next one, in list
  order, and comes back to the start after a full turn. The slider beside it sets
  the seconds on each palette (15–180 s).
- **Blob / Wide** (⌘⇧B) picks the Bloom view. Blob is one large mass in the middle
  of the frame that swells and settles. Wide lets the colour mesh fill the window.
- The **waveform** button (⌘⇧M) makes the wallpaper react to your music.
- The **display** button (⌘⇧D) draws the wallpaper on the desktop.
- **⌘→ / ⌘←** step through the palettes.

## The menu bar

Strata is a menu bar app: it has no Dock icon, and it starts with no window. The
item is the two mountains symbol, and it stays after you close the window. The menu has play/pause, music reaction, album colours, the colour
loop, the palette list, the Bloom view, the live desktop wallpaper, **Show
Player**, **Hide Player** and **Quit Strata**. The wallpaper and the music tap
keep running while the window is closed.

The palette, the loop setting and the hold time are saved in `UserDefaults` and
restored at launch. Nothing else is stored, and nothing leaves the Mac.

## What it costs

- One window, one fullscreen triangle, one fragment shader.
- 24 fps everywhere. The preview draws at 70% of the window pixels and the
  desktop at 45% of the panel, then upscales; the artwork is a smooth gradient,
  so this is not visible.
- The loop stops as soon as the window is covered or paused.
- No menu bar item? One small item, and it draws nothing.
- **Deep Black** is always on: the darkest tones crush to `#000000`, so a mini-LED
  panel can switch those pixels off.

## React to music

The waveform button, the **Playback** menu or **⌘⇧M** turns it on. The wallpaper
reads the system audio mix, so it works with Apple Music, a browser, or any app
that plays sound. The sound is only measured, never recorded or sent anywhere.

The first time, macOS asks for **System Audio Recording** permission. If you say
no, the toggle turns itself back off. To allow it later, open System Settings >
Privacy & Security > System Audio Recording. Because this app is signed ad-hoc,
a new build can ask for the permission again.

The tap runs only while the picture draws. A covered window, a paused preview, a
locked screen or a sleeping display turns it off, so an idle app costs nothing.

What the music does:

- The beat is picked from three bands: low, middle and high. Kicks, snares,
  claps, hats and loud consonants all count, not only bass. Each band is
  compared with its own short average, so a held note stops counting as a hit.
- A beat swells the mass: the view pulls in about 13% for a moment, then eases
  back out. The rise and the settle are timed in seconds, so it swells instead of
  jumping.
- Loudness lifts the glow and turns the hues a little, at most about 13 degrees,
  so the palette keeps its family.
- The swell follows the loudness of the song against its own average, not the raw
  volume. A quiet track moves as much as a loud one.
- With Apple Music playing, the album art can colour the picture, and each node
  of the mass takes one colour of the cover. A colour must own a real part of
  the art, so the soft edge of a letter gives no colour of its own. The music
  does not turn these colours: a red cover stays red, and a green one stays
  green. The album colours are a choice, not
  a rule: click the album dot, or press ⌘⇧A, to go back to your palette while the
  music still moves the picture. The app asks Music for the cover every few
  seconds, so macOS asks once for permission to control Music. If you refuse, or
  use another player, your palette stays and the loop keeps running.

## Live desktop wallpaper

The display button, the **Playback** menu or **⌘⇧D** draws the wallpaper in a
borderless window one step above the desktop picture and below the icons, one per
screen. It is not a system wallpaper replacement. The windows pause when they are
covered, when the session is locked or when the displays sleep. It needs the app
running. Start it at launch with:

```sh
open build/Strata.app --args --desktop
```

## Layout

```
Sources/StrataCore/Model/Palette.swift        twelve five-stop palettes
Sources/StrataCore/Model/PaletteCycle.swift   the colour loop and its fade
Sources/StrataCore/Model/Recipe.swift         palette, loop on/off, hold time
Sources/StrataCore/Render/ShaderTypes.swift   Uniforms mirror (stride 64)
Sources/StrataCore/Render/RenderEngine.swift  device, queue, pipeline
Sources/StrataCore/Shaders/Strata.metal       Bloom, vignette, deep black, grain
Sources/Strata/PlayerModel.swift              state and persistence
Sources/Strata/DesktopWallpaper.swift         the window above the desktop
Sources/Strata/Audio/SystemAudio.swift        system audio tap and levels
Sources/Strata/Audio/ReactionSmoother.swift   smooth swell, glow and hue
Sources/Strata/Audio/ArtworkPalette.swift     colours from the album art
Sources/Strata/Views/PlayerView.swift         preview and player bar
Sources/Strata/Views/MetalPreview.swift       the MTKView host
Sources/Strata/MenuBar.swift                  the menu bar item and its menu
Support/AppIcon.icns                          the app icon
Tools/make-icon.swift                         renders an .icon document to a PNG
```

## Known limits

- The look is fixed: there are no sliders for scale, warp or grain.
- One template only. The screen saver plug-in and the PNG export were removed;
  a previously installed `Strata.saver` still runs on its own copy of the old
  engine and no longer follows this app.
