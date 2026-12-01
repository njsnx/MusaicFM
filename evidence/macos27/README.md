# macOS 27 validation

Captured on 1 December 2026 using macOS 27.0.1 (26A434), Apple Silicon, and Xcode 27.3 beta (27C5020n), with the macOS 27.3 SDK. Both products target macOS 27.0 and use version 1.3.0/build 15.

## Screenshots

These are real rendered pixels using clearly labelled local fixture albums. They establish AppKit rendering and preferences-app layout, not live Spotify/Last.fm access.

![Native preferences app](preferences-app-fixture.png)

![Landscape fixture wall](fixture-wall-1200x720.png)

![Portrait fixture wall](fixture-wall-780x860.png)

## Automated checks

| Check | Result |
| --- | --- |
| Provider fixtures | 359 assertions passed |
| Preferences and storage fixtures | 290 assertions passed |
| AppKit renderer | 41 assertions passed |
| Native preferences UI | 37 assertions passed |
| Debug and Release builds | Both products built without warnings |
| Packaged archive | Extracted app/saver signatures verified; arm64; macOS 27.0 minimum |


The final results are recorded in the adjacent text files and reproduced with the scripts under `tests/`.

- Provider fixtures exercise pagination boundaries, stale-source responses, invalid payloads, HTTP failures, token refresh coalescing/rotation, PKCE, revoked credentials, persistence failures and cancellation.
- Preferences fixtures exercise secret-free snapshots, private file ownership/permissions, unsafe paths, corruption recovery, legacy imports, separate-process reload mocked Keychain states and cache-before-credential commit ordering. They fail if a real personal defaults or Keychain API is used.
- The AppKit renderer harness exercises repeated unchanged layouts, resizing, finite geometry, lifecycle cycles, failed images, cancellation, stale completions and refresh completion ownership.
- The native preferences harness exercises actual nib loading and the programmatically initialized preview, controls, asynchronous Save behavior, offline settings-only saves, and sign-in callback races with held refresh completions.

## Snapshot handoff

The companion is the sole writer of `/Users/Shared/MusaicFM-<uid>/settings.plist`. Its containing directory is owned by the current user with mode 0700; the atomically replaced file has mode 0600. It contains validated settings and artwork metadata, excluding Spotify credentials. The system saver reads this file at activation and on a committed-settings notification. It never writes another application's protected preferences container.

Cached Spotify artwork is bound to its source selection. A new grant clears previous artwork before credentials are committed; a source change cannot silently relabel an older cache. Settings-only saves can reuse artwork already known to match the selected source while offline.

A separate process running under a read-only sandbox successfully imported a 96-artwork fixture snapshot, including its configured rows/source, and confirmed no credentials were present. See [probe output](sandboxed-snapshot-reader.txt). Its process name deliberately selects the host code path; it is a local test reader, **not Apple's legacyScreenSaver process**. The custom sandbox policy tests read-only file access, not every entitlement or TCC condition of Apple's host.

Music-service authentication and metadata fetching belong to the preferences app. An owned Last.fm key is optional and stored in Keychain, with no source/settings publication during credential editing. New grants use authorization code with PKCE/state and exact callback validation; credentials remain in that app's Keychain item. The screensaver renders the last exported Spotify artwork metadata. Opening the app refreshes the selected music source. The snapshot stores image URLs; offline display also depends on SDWebImage's image cache, which is not a guaranteed permanent image archive.

The complete native preferences screenshot was captured during development at 13:06 GMT. The fixture wall screenshots and test reports were subsequently regenerated against the repaired code. The Last.fm API Key control was added after that native screenshot. Its wiring, secure input and geometry are verified by the UI suite; its final system-composited screenshot awaits unlock. Partial cacheDisplay captures are excluded.

## Live Last.fm result

One actual request through Manager/Factory/Parser returned HTTP 403 and no artwork. A minimal endpoint diagnostic then confirmed a valid JSON response with API error **33**: the inherited API key owner requires an active Pro subscription for the requested user-album method. An unauthenticated baseline returned the normal missing-parameter error, establishing endpoint reachability. See [live driver output](lastfm-live.txt) and [sanitized API diagnosis](lastfm-endpoint-diagnostic.txt). Keys, full request URLs and raw payloads are excluded.

The app now accepts an owned eligible Last.fm API key in its secure credential sheet. Its use and error handling have offline fixtures; live success with an owned key has not been claimed. No subscription, account or payment changes were made.

## Remaining acceptance

The computer-use tool reported the Mac locked when asked to inspect the system screensaver settings. Manual unlock was requested. Actual system-host preview/idle/lock-screen operation, sleep/wake, multiple physical displays, reboot persistence and live provider login remain unverified until those checks can run. No claim of a fully accepted release is made from the fixture screenshots or a successful build.

The local build is prepared for review, not published/notarized distribution. Temporary saver installation and synthetic shared settings used for the probe were removed afterward. No wallpaper selection, upstream issue comments, releases or merges were made.
