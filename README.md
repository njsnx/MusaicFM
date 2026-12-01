# MusaicFM for macOS 27

An album-art screensaver inspired by Apple's iTunes screensaver, using Apple Music, Spotify or Last.fm artwork. This fork targets **macOS 27 or later** and includes a standalone preferences app.

![MusaicFM settings with live Apple Music artwork](evidence/music-preferences/live-apple-music-settings.png)

## Build

Use Xcode with the macOS 27 SDK selected, then run:

```sh
./scripts/build.sh
```

The archive `build/MusaicFM-macOS27.zip` contains:

- `MusaicFM.saver`
- `MusaicFMPreferences.app`

The script builds the architectures supported by the selected SDK and signs locally with an ad-hoc identity. A downloaded release needs Developer ID signing and notarization before public distribution; this PR does not publish a release. Set `MUSAICFM_SIGN_IDENTITY` to a configured Developer ID identity when preparing distribution.

In Xcode, use the **MusaicFMPreferences** scheme to configure and preview artwork. The saver scheme builds the plug-in; use System Settings to test it inside the system host. The old ScreenSaverEngine command-line launch scheme has been removed.

## Install and configure

1. Open `MusaicFM.saver` to install it for your user.
2. Copy `MusaicFMPreferences.app` to Applications and open it.
3. Choose Apple Music, a Last.fm source or sign in to Spotify, then click **Save Settings**. If Last.fm rejects the bundled key, use **API Key…** in the Last.fm section to save your own eligible key.
4. Select MusaicFM in System Settings → Wallpaper → Screen Saver.

Use the preferences app even when macOS does not show an Options button. Artwork metadata for all services is fetched by the app and saved for the screensaver; open the app again to refresh it. Spotify tokens and an owned Last.fm key stay in the app's Keychain item and are never included in the artwork/settings snapshot read by the saver. Previously cached image downloads remain subject to the system's cache retention and network availability.

To migrate an older installation, choose **File → Import Existing Settings…** in the preferences app and select the old `com.obrhoff.musaicfm.preferences.*.plist`. macOS may require choosing the file explicitly because the old screensaver container is protected. Existing non-container preferences migrate automatically when readable. The original file is not modified by import.

The inherited Last.fm key returned HTTP 403 / API error 33 during live validation: its owner needs an active Pro subscription for the user-album method. The endpoint is reachable; this is an API-access restriction, separate from macOS rendering. An owned eligible key can be configured without editing code. See the [sanitized live diagnosis](evidence/macos27/lastfm-endpoint-diagnostic.txt).

The bundled Spotify client registration is inherited from upstream. On **1 December 2026**, a local development build containing this callback repair completed live browser sign-in with PKCE for the tested account using that original registration, and displayed real artwork from saved albums (labelled **Played Albums**), liked songs and **New Releases**. That development build’s installed saver also rendered the real New Releases tile wall in System Settings' screen saver preview, with continuing frame changes. The callback repair accepts the root-slash form of the inherited empty-path callback while retaining origin/state checks; token exchange still uses the original registered redirect URI. This proves those flows for the tested account, not access for every account or future service availability. Token-expiry refresh and full-screen/idle/lock-screen operation remain separate acceptance checks. See the [live verification notes](evidence/macos27/README.md#live-spotify-result). The local build is not a notarized or published release.

## Preview and animation

Choose a service at the top of Settings, select its artwork source, then use **Refresh Artwork**. Each service uses the same source, refresh, cancellation and status layout. Recently fetched sources are reused for 15 minutes when you switch back; **Refresh Artwork** explicitly fetches again. Failed requests have a short retry delay. Save Settings applies the chosen artwork and animation to the system screensaver.

**Rows** controls the grid density. **Interval** controls the time between updates. **Changes** sets the minimum and maximum number of tiles updated at each interval; the default is **5 to 10**. For example, with a five-second interval, each update chooses a random count from five through ten and updates that many distinct visible tiles. Set both fields to the same number for a fixed batch size. Counts are bounded to 1–50 and capped by the number of visible tiles. Each chosen tile gets a different cover, preferring images not already on the wall when available; a library with only one distinct image remains static.

Choose **Random mix**, one transition, or **Choose animations…** to mix selected transitions. Crossfade, flip, and slides in all four directions are available. Slides move the old and new covers together. Multi-tile updates use small random start offsets, and Reduce Motion disables the animated movement.

[UI and animation verification](evidence/music-preferences/README.md) · [Service icon sources](docs/brand-assets.md)

## Apple Music

Choose **Apple Music**, allow access to Music when macOS asks, and select a source:

- **Library**: albums in your personal Music library.
- **Favourite Albums**: albums marked as favourites in Music.
- **Favourite Songs**: albums containing a favourite song.
- **Playlist**: albums represented in a selected Music playlist.
- **Recently Added (90 days)** or **Recently Played (90 days)**: albums with qualifying tracks in that window.

Music must be installed and able to expose your library. Choose an album limit, use **Refresh** to update artwork, and **Save Settings** to publish it to the screensaver. **Cancel** stops a scan and preserves the previous saved wall. The limit counts distinct albums, so a playlist can yield fewer covers than its song count. Albums without accessible artwork are skipped.

The companion reads Music through its local scripting interface. It copies and normalizes artwork into a private local cache; it does not play music, change your library, or download audio. The screensaver reads the saved artwork and needs no Music access. An Apple Music subscription alone does not make the whole catalog a library source: the selected content must be exposed by Music. Cached artwork remains available after the companion quits; refresh it manually after library changes. If access is denied, enable MusaicFM Preferences → Music in System Settings → Privacy & Security → Automation, then refresh.

See [Apple Music verification](evidence/apple-music/README.md) for offline tests and the separately recorded laptop checks.

## Verification

```sh
./tests/provider-tests.sh
# Settings and provider tests:
./tests/run-preferences-tests.sh
./tests/apple-music-preferences-tests.sh
./tests/apple-music-provider-tests.sh
./scripts/apple-music-cache-tests.sh
./tests/artwork-batch-preferences-tests.sh
# After building Debug:
./tests/music-preferences-ui-tests.sh
./tests/artwork-batch-renderer-tests.sh
# Build Debug first for the local fixture hook:
xcodebuild -project MusaicFM.xcodeproj -scheme MusaicFM -configuration Debug \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
./tests/run-renderer-tests.sh
```

The offline suites use fake provider responses, temporary private settings and labelled local artwork. They do not access personal defaults, Keychain items or Spotify accounts. See [macOS 27 evidence](evidence/macos27/README.md) for exact results, screenshots and the distinction between AppKit tests and system-host validation.

[Original investigation](docs/macos-investigation-and-repair-plan.md) · [Upstream project](https://github.com/obrhoff/MusaicFM) · [MIT license](LICENSE)
