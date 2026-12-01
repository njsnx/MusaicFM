# Setup, troubleshooting and development

Start with the [README](../README.md) for installation, screenshots and a summary of this fork's changes.

## How settings reach the screensaver

MusaicFMPreferences fetches artwork and saves a settings/artwork snapshot for the screensaver. The saver reads that snapshot and renders the wall. Open the settings app to change a source or refresh its data, then use **Save Settings** to apply it.

Spotify tokens and an owned Last.fm key stay in the settings app's Keychain item. They are not included in the snapshot. Apple Music artwork is exported into a private local cache; Spotify and Last.fm image display also depends on downloaded-image cache retention and network availability.

Source results are reused for 15 minutes. **Refresh Artwork** bypasses that cache. Failed automatic requests have a 60-second retry delay; cancellation does not add a retry delay. Changing only the animation settings does not make old artwork count as freshly fetched.

## Open settings from the system panel

Development builds provide the standard configuration-sheet hook in Apple's
screensaver host. When macOS exposes **Options** for MusaicFM, it opens a small
sheet with **Open MusaicFM Settings** and **Done**. Open Settings launches the
installed companion; selecting, previewing or querying the saver does not launch
an app automatically. A failed launch leaves the sheet open with a retry message.

Install both the saver and the companion. The launcher prefers the companion in
`/Applications`, then your own `~/Applications`, then the registered application.
It keeps Music access, credentials and settings editing in that normal app.

The published 1.5.0 release predates this launcher. Actual Options visibility and
launch permission in the macOS 27 system panel remain a separate acceptance check;
the [launcher receipt](../evidence/options-launcher/README.md) records the current
evidence. You can always open **MusaicFMPreferences** from Applications directly.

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

Local builds use ad-hoc signing by default. Set `MUSAICFM_SIGN_IDENTITY` to a Developer ID Application identity to sign a distribution candidate instead. `scripts/package.sh` signs staging copies outside the workspace, verifies both bundles and includes the project and dependency licenses. `scripts/build.sh` itself does not notarize or publish.

In Xcode, use the **MusaicFMPreferences** scheme to configure and preview artwork. The **MusaicFM** scheme builds the saver plug-in; test it through System Settings in Apple's screensaver host. The old ScreenSaverEngine command-line launch scheme has been removed.

## Publish a new version

Version [1.5.0 is already published](https://github.com/njsnx/MusaicFM/releases/tag/v1.5.0). Its [release receipt](../evidence/releases/1.5.0/README.md) records the accepted Apple ticket, source commit, distribution checksum and public-download checks. Keep that tag and its ZIP unchanged. Changes made on `master` after publication belong in a later version.

For a new release, update both targets to the same marketing version and build number, update `packaging/release-notes.md`, complete the applicable regression and live checks, then commit and push the release revision. Run from that clean checkout with GitHub CLI access, a Developer ID Application identity and a configured notarytool Keychain profile:

```sh
MUSAICFM_NOTARY_PROFILE=MusaicFM ./scripts/publish.sh
```

Set `MUSAICFM_SIGN_IDENTITY` explicitly if more than one Developer ID identity is available. The script builds and signs the archive, waits for Apple's notarization result, verifies that the accepted ticket covers the exact archive and both bundle hashes, staples the preferences app and creates the final ZIP. It publishes the GitHub release and updates `njsnx/homebrew-tap/Casks/musaicfm-modern.rb` with the final ZIP's SHA-256. The cask installs both products and requires Apple silicon and macOS 27 or later.

If publication stops after Apple accepts the original `build/MusaicFM-macOS27.zip`, retain that file and the unchanged release checkout. `./scripts/publish.sh --resume` looks up the existing accepted submission through the notarytool profile rather than rebuilding or uploading again. The current scripts also support retrieving an accepted submission through configured `asc` CLI credentials:

```sh
MUSAICFM_NOTARY_BACKEND=asc ./scripts/publish.sh --resume
```

The ASC backend supports resuming an accepted archive only; it does not submit a new archive. Its status/log retrieval uses the existing App Store Connect CLI authentication, without copying credentials into the repository. The archive SHA-256 and both signed bundle hashes must match Apple's ticket before packaging continues.

The ASC resume option was added after the `v1.5.0` tag. Use it for a future release whose committed scripts include that option and whose unchanged source revision produced the retained archive. For 1.5.0, the original publication used the equivalent verified ASC recovery recorded in its release receipt. Do not move its tag to acquire newer scripts.

For an already published version, `publish.sh` requires HEAD to equal the existing release tag and reuses the public ZIP. A checkout of a later `master` commit deliberately fails this check. This prevents a documentation or script change from silently replacing published binaries. Keep ZIPs on GitHub Releases, the generated cask in the tap, and safe publication receipts under `evidence/releases/`; generated files under `build/` stay ignored.

## Run the regression suites

For the Swift migration, run the complete local verification workflow:

```sh
./scripts/verify-swift-migration.sh
```

It builds Debug and Release, runs the Swift core package tests, preserves the
existing compatibility suites and exercises the actual SwiftUI model/hosting
controller with isolated settings and injected providers. Reports go under ignored
`build/swift-migration/verification/`, leaving dated historical receipts untouched.
The native harness requires macOS 27 and the selected Xcode toolchain. The pure core
can also be checked separately with `swift test --package-path MusaicCore`.

The companion uses Swift 6 checking and the local `MusaicCore` package. The native
Objective-C harness entry points now link through the Swift driver so that they
retain the current helper's Swift runtime and package dependencies. Legacy UI
fixtures remain checks of the retained AppKit controller; the separate
`tests/swift-companion-tests.sh` fixture checks the production SwiftUI controller.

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
