# macOS 27 validation

This page preserves the original compatibility and PR checks. The subsequent Developer ID signed, Apple-notarized **1.5.0 (17)** publication is recorded in the [release evidence](../releases/1.5.0/README.md); the development-build statements below describe the earlier artifacts.

Captured on 1 December 2026 using macOS 27.0.1 (26A434), Apple Silicon, and Xcode 27.3 beta (27C5020n), with the macOS 27.3 SDK. Both products target macOS 27.0 and use version 1.3.0/build 15.

## Screenshots

These are real rendered pixels using clearly labelled local fixture albums. They establish AppKit rendering and preferences-app layout, not live Spotify/Last.fm access.

![Native preferences app](preferences-app-fixture.png)

![Landscape fixture wall](fixture-wall-1200x720.png)

![Portrait fixture wall](fixture-wall-780x860.png)

## Automated checks

The following table preserves the earlier fixture run; the later Spotify callback regression run is recorded separately below.

| Check | Result |
| --- | --- |
| Provider fixtures | 359 assertions passed |
| Preferences and storage fixtures | 290 assertions passed |
| AppKit renderer | 41 assertions passed |
| Native preferences UI | 37 assertions passed |
| Debug and Release builds | Both products built without warnings |
| Packaged archive | Extracted app/saver signatures verified; arm64; macOS 27.0 minimum |


The adjacent text files include later reruns, so their latest counts can differ from the historical table. See the isolated PR #1 validation section below; the scripts under `tests/` reproduce those checks.

- Provider fixtures exercise pagination boundaries, stale-source responses, invalid payloads, HTTP failures, token refresh coalescing/rotation, PKCE, revoked credentials, persistence failures and cancellation.
- Preferences fixtures exercise secret-free snapshots, private file ownership/permissions, unsafe paths, corruption recovery, legacy imports, separate-process reload mocked Keychain states and cache-before-credential commit ordering. They fail if a real personal defaults or Keychain API is used.
- The AppKit renderer harness exercises repeated unchanged layouts, resizing, finite geometry, lifecycle cycles, failed images, cancellation, stale completions and refresh completion ownership.
- The native preferences harness exercises actual nib loading and the programmatically initialized preview, controls, asynchronous Save behavior, offline settings-only saves, and sign-in callback races with held refresh completions.

## Snapshot handoff

The companion is the sole writer of `/Users/Shared/MusaicFM-<uid>/settings.plist`. Its containing directory is owned by the current user with mode 0700; the atomically replaced file has mode 0600. It contains validated settings and artwork metadata, excluding Spotify credentials. The system saver reads this file at activation and on a committed-settings notification. It never writes another application's protected preferences container.

Cached Spotify artwork is bound to its source selection. A new grant clears previous artwork before credentials are committed; a source change cannot silently relabel an older cache. Settings-only saves can reuse artwork already known to match the selected source while offline.

A separate process running under a read-only sandbox successfully imported a 96-artwork fixture snapshot, including its configured rows/source, and confirmed no credentials were present. See [probe output](sandboxed-snapshot-reader.txt). Its process name deliberately selects the host code path; it is a local test reader, **not Apple's legacyScreenSaver process**. The custom sandbox policy tests read-only file access, not every entitlement or TCC condition of Apple's host.

Music-service authentication and metadata fetching belong to the preferences app. An owned Last.fm key is optional and stored in Keychain, with no source/settings publication during credential editing. New grants use authorization code with PKCE/state and callback validation, including the narrow root-slash normalization described below; credentials remain in that app's Keychain item. The screensaver renders the last exported Spotify artwork metadata. Opening the app refreshes the selected music source. The snapshot stores image URLs; offline display also depends on SDWebImage's image cache, which is not a guaranteed permanent image archive.

The complete native preferences screenshot was captured during development at 13:06 GMT. The fixture wall screenshots and test reports were subsequently regenerated against the repaired code. The Last.fm API Key control was added after that native screenshot. Its wiring, secure input and geometry are verified by the UI suite; its final system-composited screenshot awaits unlock. Partial cacheDisplay captures are excluded.

## Live Last.fm result

One actual request through Manager/Factory/Parser returned HTTP 403 and no artwork. A minimal endpoint diagnostic then confirmed a valid JSON response with API error **33**: the inherited API key owner requires an active Pro subscription for the requested user-album method. An unauthenticated baseline returned the normal missing-parameter error, establishing endpoint reachability. See [live driver output](lastfm-live.txt) and [sanitized API diagnosis](lastfm-endpoint-diagnostic.txt). Keys, full request URLs and raw payloads are excluded.

The app now accepts an owned eligible Last.fm API key in its secure credential sheet. Its use and error handling have offline fixtures; live success with an owned key has not been claimed. No subscription, account or payment changes were made.

## Live Spotify result

The live observations below were captured in the local development build with this Spotify callback repair before the isolated PR #1 rebuild. They are separate from the isolated build/regression checks recorded below and do not establish a live sign-in on that rebuilt binary.

On **1 December 2026**, live sign-in succeeded for the tested account using the original inherited Spotify client registration and browser-based authorization code with PKCE. The verified callback contained an authorization code and matching state; no user information, fragment or duplicate parameters were present. Credentials, callback URLs, codes, state values and personal album titles are excluded from these notes.

The previous generic rejection was caused by a root slash in the returned callback path: the inherited registered callback has an authority and an empty path. Validation now accepts `/` only when the expected path is empty and its authority is present. Scheme, host, port, user information, fragment, duplicate-parameter and state checks remain enforced. Token exchange continues to send the original registered redirect URI. Verified OAuth denials and provider errors now have distinct, sanitized messages.

Real artwork was inspected in the preferences app for all three Spotify sources: saved albums (**Played Albums**), liked-song albums and **New Releases**. Saving New Releases exported mode `3`, five rows, a six-second delay and 100 artworks to the shared settings snapshot. A recursive check found no credential keys; the snapshot retained file mode `0600` inside its `0700` directory.

Both Debug products built successfully. The later native preferences UI regression run passed **121 assertions with zero failures**, separately from the earlier 37-assertion result above. It covers the root-slash callback, retained PKCE verifier, invalid callback origin/state, duplicate parameters, OAuth errors and callbacks arriving after window closure. These fixtures do not themselves perform live authentication.

This live result is limited to the tested account and app session. It does not establish token-expiry refresh or relaunch persistence. The local build has not been notarized or published.

## System-host preview

On **1 December 2026**, the earlier local development build’s newly built, locally signed saver was installed in the current user's `Library/Screen Savers` directory and selected in System Settings → Wallpaper → Screen Saver. The actual system preview was initially black, then rendered the real 100-artwork New Releases tile wall and continued changing frames. `lsof` confirmed that Apple's running `legacyScreenSaver` processes had the installed MusaicFM module mapped. This establishes rendering in the system preview, separately from the fixture harness and preferences-app preview.

The existing 20-minute screen saver timeout and Golden Gate Sunset wallpaper were retained. Launching the native ScreenSaverEngine for a full-screen check reached the locked Mac; the full-screen artwork result still requires confirmation after unlock. Idle/lock-screen behavior, sleep/wake and reboot persistence are not established by the system preview.

## PR #1 isolated validation

After porting only the Spotify callback repair and its regression tests onto `codex/macos27-compatibility`, both products were rebuilt in an isolated checkout targeting macOS 27.0, version 1.3.0/build 15. The source outside the authentication import, error enum and callback block matches the previous PR #1 revision; the project, dependencies and provider implementations are unchanged.

| Check | Result |
| --- | --- |
| Provider fixtures | 359 assertions, zero failures |
| Preferences/storage fixtures | 290 assertions, zero failures; no real defaults/Keychain access |
| AppKit renderer | 41 assertions, zero failures |
| Native preferences UI | 121 assertions, zero failures |
| Debug and Release builds | Both products succeeded without compiler warnings |
| Release ZIP | Both extracted bundle signatures verified |

**811 assertions passed.** The native UI report beside this file is from this isolated checkout. The live-account and system-preview observations above remain separate development-build evidence; a fresh account, relaunch, token-expiry refresh and full-screen/idle/lock-screen acceptance are not established by these offline tests.

## Remaining acceptance

The earlier system-settings inspection was blocked by the Mac being locked; the later actual system preview is now verified as described above. Full-screen/idle/lock-screen operation, sleep/wake, multiple physical displays and reboot persistence remain unverified. Live Spotify sign-in and its three app-preview sources are verified; live Last.fm success with an eligible key remains unverified. No claim of a fully accepted release is made from the fixture screenshots or a successful build.

The local build is prepared for review, not published/notarized distribution. The earlier temporary saver installation and synthetic shared settings used for the sandbox probe were removed afterward. No upstream issue comments, releases or merges were made.
