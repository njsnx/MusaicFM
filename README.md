# MusaicFM for macOS 27

An album-art screensaver for **Apple Music, Spotify and Last.fm**, inspired by Apple's iTunes screensaver.

**This is a maintained fork of [the original MusaicFM project](https://github.com/obrhoff/MusaicFM).** The original project and its contributors made this screensaver possible; this fork builds on their work with macOS 27 fixes and new features.

The development branch introduces a SwiftUI companion with a typed Swift core,
while retaining the tested AppKit renderer and installed settings format. See the
[migration plan](docs/swift-migration-plan.md) and [migration verification](evidence/swift-migration/README.md).
Development builds also advertise a configuration sheet with **Open MusaicFM Settings**
for system panels that expose the standard **Options** button; see the
[launcher verification](evidence/options-launcher/README.md).
The published 1.5.0 download below remains the earlier release.

## What's changed

- **macOS 27 fixes:** a standalone settings app, reliable settings handoff to the screensaver, and repairs to rendering, resizing and animation cleanup.
- **Apple Music support:** artwork from your library, favourite albums or songs, playlists, and recently added or played albums.
- **Spotify repairs:** browser-based sign-in, safer credential storage, and fixes for missing or duplicated artwork results.
- **Consistent settings:** service logos, a larger live preview, and shared refresh, progress and cancellation controls.
- **Less reloading:** switching back to a source reuses its artwork for 15 minutes. Use **Refresh Artwork** whenever you want a fresh read.
- **More control over movement:** change **5–10 random tiles** per interval by default, or choose your own range. Pick Crossfade, Flip, slides in four directions, Random mix, or a custom mix. Small random delays keep batches from moving in unison.

## Screenshots

The installed **1.5.0 (17)** build, showing real artwork from Apple Music and Spotify on macOS 27. These are live previews in the settings app.

| Apple Music | Spotify |
| --- | --- |
| ![Apple Music settings with library artwork and Flip selected](evidence/music-preferences/installed-flip-preview.png) | ![Spotify settings with saved artwork and Random mix selected](evidence/music-preferences/installed-spotify-settings.png) |

<details>
<summary>See MusaicFM selected in macOS Screen Saver settings</summary>

<img src="evidence/music-preferences/installed-system-settings-sheet.png" alt="MusaicFM selected in macOS Screen Saver settings, with album artwork visible in the preview" width="460">

</details>

## Get started

This fork requires an **Apple silicon Mac running macOS 27 or later**. Version **1.5.0** is signed with Developer ID and notarized by Apple. See the [publication receipt](evidence/releases/1.5.0/README.md) for the signing, download and Homebrew checks.

Install the screensaver and settings app with Homebrew:

```sh
brew install --cask njsnx/tap/musaicfm-modern
```

If Homebrew asks you to trust the third-party cask, run `brew trust --cask njsnx/tap/musaicfm-modern` and repeat the install command. Homebrew installs both components; open **MusaicFMPreferences** from Applications and continue at step 3 below.

For manual installation, [download the 1.5.0 ZIP](https://github.com/njsnx/MusaicFM/releases/download/v1.5.0/MusaicFM-1.5.0-macOS27.zip), unzip it, then:

1. Open **MusaicFM.saver** to install it for your user.
2. Copy **MusaicFMPreferences.app** to Applications and open it.
3. Choose a service and artwork source. Allow Music access for Apple Music, or sign in for Spotify.
4. Set the rows, interval, number of changes and transition style, then click **Save Settings**.
5. Select **MusaicFM** in System Settings → Wallpaper → Screen Saver.

Use the standalone settings app even if macOS doesn't show an Options button. Set both **Changes** values to the same number for a fixed batch size. **Choose animations…** lets you mix only the transitions you want; Reduce Motion disables animated movement.

Apple Music reads your personal library through the Music app, including favourite albums, albums containing favourite songs, playlists, and albums added or played in the last 90 days. Content needs to be available to the Music app; this is not a search of the full Apple Music catalog. Last.fm may require your own eligible API key.

To build from source, select Xcode with the macOS 27 SDK and run `./scripts/build.sh`. Local builds use an ad-hoc signing identity by default. See the [setup, troubleshooting and development guide](docs/setup.md) for signing, importing old settings, service access and test commands.

## Checked on a real Mac

The released **1.5.0 (17)** build passed **2,220 automated assertions**, with warning-free Debug and Release builds. Live checks on **macOS 27.0.1** displayed 96 Apple Music albums and 125 Spotify liked-song album records. Quick source switches used the cache, and Apple's screensaver host loaded the installed build and rendered its saved artwork.

Idle activation, lock-screen operation and multiple displays were not separately tested in the final pass. See the [verification notes and screenshots](evidence/music-preferences/README.md) for the exact checks and their scope.

## Credits

Thanks to **[obrhoff/MusaicFM](https://github.com/obrhoff/MusaicFM)** and all original contributors. The inherited [MIT license](LICENSE), including its **John Coates (2015)** copyright notice, is retained. [Service logo sources](docs/brand-assets.md) are documented separately.
