# Setup, troubleshooting and development

Start with the [README](../README.md) for installation, screenshots and a summary of this fork's changes.

## How settings reach the screensaver

MusaicFMPreferences fetches artwork and saves a settings/artwork snapshot for the screensaver. The saver reads that snapshot and renders the wall. Open the settings app to change a source or refresh its data, then use **Save Settings** to apply it.

Spotify tokens and an owned Last.fm key stay in the settings app's Keychain item. They are not included in the snapshot. Apple Music artwork is exported into a private local cache; Spotify and Last.fm image display also depends on downloaded-image cache retention and network availability.

Source results are reused for 15 minutes. **Refresh Artwork** bypasses that cache. Failed automatic requests have a 60-second retry delay; cancellation does not add a retry delay. Changing only the animation settings does not make old artwork count as freshly fetched.

## Import older settings

Choose **File → Import Existing Settings…** in the settings app and select the old `com.obrhoff.musaicfm.preferences.*.plist`. macOS may require choosing the file explicitly because the old screensaver container is protected. Readable non-container preferences migrate automatically. Import does not modify the original file.

## Apple Music

Choose **Apple Music** and allow access to Music when macOS asks. Available sources are **All albums**, **Favourite albums**, **Favourite songs**, **Playlist**, **Recently added** and **Recently played**. The last two use a 90-day window.

Music must be installed and able to expose your library. The album limit counts distinct albums, so a playlist may produce fewer covers than its song count. Albums without accessible artwork are skipped. **Cancel** stops a scan and preserves the previous saved wall.

The app reads Music's local scripting interface. It copies artwork into a private cache without playing music, changing the library or downloading audio. The screensaver itself needs no Music automation access. An Apple Music subscription alone does not expose the full catalog as a source; the selected content must be available through the Music app.

If access is denied, enable the preferences app's Music access in **System Settings → Privacy & Security → Automation**, then refresh. Cached artwork remains available after the settings app quits; refresh after library changes.

[Apple Music checks and source counts](../evidence/apple-music/README.md)

## Spotify and Last.fm

Spotify uses browser-based sign-in with PKCE and callback/state checks. Choose **Saved albums**, **Liked songs** or **New releases**. Live sign-in and artwork were verified for the tested account using the inherited Spotify client registration; access for other accounts remains subject to Spotify's service and app-access rules.

If Last.fm rejects the bundled key, use **API Key…** in its settings to save your own eligible key. During live validation, the inherited key returned HTTP 403 / API error 33 for the user-album method, indicating that its owner required an active Pro subscription. This is a service-access issue, separate from macOS rendering.

[Spotify and Last.fm diagnostics](../evidence/macos27/README.md)

## Build and signing

With Xcode and the macOS 27 SDK selected, run from the repository root:

```sh
./scripts/build.sh
```

This builds both schemes and creates `build/MusaicFM-macOS27.zip` containing `MusaicFM.saver` and `MusaicFMPreferences.app`. The script builds the architectures supported by the selected SDK, signs the packaged copies locally with an ad-hoc identity, and verifies their signatures.

For distribution, configure a Developer ID identity through `MUSAICFM_SIGN_IDENTITY` and complete notarization separately. The script does not notarize or publish a release.

In Xcode, use the **MusaicFMPreferences** scheme to configure and preview artwork. The **MusaicFM** scheme builds the saver plug-in; test it through System Settings in Apple's screensaver host. The old ScreenSaverEngine command-line launch scheme has been removed.

## Run the regression suites

These commands run from the repository root. The native UI and renderer harnesses require the Debug products; the current UI link scripts use Apple Silicon build objects.

```sh
./scripts/build.sh Debug

./tests/provider-tests.sh
./tests/run-preferences-tests.sh
./tests/apple-music-preferences-tests.sh
./tests/apple-music-provider-tests.sh
./scripts/apple-music-cache-tests.sh
./tests/artwork-batch-preferences-tests.sh
./tests/source-artwork-cache-tests.sh
./tests/source-cache-review-tests.sh

./tests/run-renderer-tests.sh
./tests/artwork-batch-renderer-tests.sh
./tests/artwork-transition-tests.sh
./tests/artwork-cache-renderer-tests.sh
./tests/music-preferences-ui-tests.sh
./tests/apple-music-ui-tests.sh
./tests/run-preferences-ui-tests.sh
```

The offline suites use injected provider responses, temporary settings and labelled local artwork. They do not authenticate live accounts or establish system-host behavior. Some harnesses write reports into the repository's evidence folders; review generated changes before committing them.

[Final UI, cache and animation verification](../evidence/music-preferences/README.md) · [Original investigation](macos-investigation-and-repair-plan.md)
