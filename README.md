# Strata

A live wallpaper for your Mac. Metal draws it fresh on every frame, so nothing
is pre-rendered: the shapes and colors are new each time you look.

## Features

1. Two shapes: a **Blob** in the middle, or **Fullscreen**.
2. Reacts to music. Any app works, and Apple Music adds the album colors.
3. **Lyrics** in the middle: Apple Music songs show their synced lyrics,
   carved into the blob in a rounded font, word by word as they are sung.
   Other apps use speech recognition on this Mac.
4. **Color Loop** fades through colors without a jump.
5. Twelve palettes, from Ember to Deep Ice.
6. Draws on the desktop, under your windows and files.
7. Menu bar app. No Dock icon, and no window in your way.
8. Stays quiet: 24 fps, and it stops drawing when nothing can see it.

## Install

Get `Strata.dmg` from the [latest release](https://github.com/gantant/strata/releases/latest).
Open it and drag **Strata** to **Applications**.

The app is not notarized by Apple. macOS may block the first open. Right-click
the app, choose **Open**, then **Open** again.

## Use

Strata lives in the menu bar, as the two mountains. The menu has every switch.

| Key | Does |
| --- | --- |
| ⌘⇧M | react to the music |
| ⌘⇧A | album art colors, or your palette |
| ⌘⇧L | color loop |
| ⌘⇧B | Blob or Fullscreen |
| ⌘⇧D | use as desktop wallpaper |
| ⌘→ ⌘← | next or previous palette |

- Click a color dot to pick a palette. The first dot holds the album colors.
- The first time you react to music, macOS asks for **System Audio Recording**
  permission. For the speech fallback, it also asks for **Speech Recognition**.
  Strata measures and understands the sound on this Mac. It never records it,
  and never sends the sound.
- For Apple Music, Strata looks up synced lyrics from [LRCLIB](https://lrclib.net),
  an open lyrics database. It sends only the track name, artist, album, and
  length. If a song has no synced lyrics there, Strata listens for words with
  speech recognition that runs on this Mac. Lyrics show only with **React to
  Music** on.
- Start on the desktop at login: `open /Applications/Strata.app --args --desktop`

## Build

Needs Xcode.

```sh
./build.sh              # build/Strata.app
./build.sh run          # build, then open
Packaging/make-dmg.sh   # build/Strata-1.0.dmg
```

## Files

```
Sources/StrataCore   palettes, color loop, settings, renderer, shader
Sources/Strata       app model, desktop wallpaper, audio tap, menu bar, views
Support              Info.plist, and the app icon
Packaging            the background and the script for the disk image
```
