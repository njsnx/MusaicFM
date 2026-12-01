# Apple Music verification

This feature is stacked on the macOS 27 compatibility changes. The helper reads the personal Music library and exports artwork into a private cache. The system screensaver consumes the saved snapshot without sending Music Apple Events.

## Offline validation

Tests inject provider responses and use private temporary settings and generated artwork. They do not read the personal Music library, personal defaults, credentials, or network services.

- `tests/apple-music-provider-tests.sh`: library/playlist identity, favourites, recent-date windows, album deduplication, sparse optional fields, cloud artwork, cancellation, main-thread completion, and stale-source rejection.
- `scripts/apple-music-cache-tests.sh`: normalization, corrupt/oversized input, metadata stripping, cache bounds, immutable publication, concurrency, owner/permission checks, and symlink rejection.
- `tests/apple-music-preferences-tests.sh`: all six source modes, archive/snapshot round trips, provenance, limits, backward compatibility, and cross-provider sign-out boundaries.
- `tests/apple-music-ui-tests.sh`: native controls, layout, playlist IDs, progress/cancellation, denied access, source changes, and window-close safety.
- Existing provider, preferences, renderer and native preferences suites cover compatibility with Last.fm and Spotify and host snapshot loading.

Final feature-suite results: **149 provider + 127 cache + 191 Apple Music settings + 37 native Apple Music UI assertions**, all passing. Existing regression suites also pass: **469 Manager/provider + 290 base settings + 98 renderer assertions**. See the adjacent text reports. The two active-scan source/limit assertions failed before the selection-capture fix and passed after it.

An isolated checkout of code commit `033ad26b9d490f882d21f8a77b8cbe2d52b0ebd7` built both Debug and Release products without warnings/errors. Its original native preferences suite passed **37 assertions**, and its Apple Music native suite passed **37 assertions**. Total across the eight suites: **1,398 assertions, zero failures**. The unpacked Release ZIP passes strict signature validation for both arm64 bundles; Music Automation entitlements are present only in the helper, and the provider class is absent from the saver. See [build-and-archive.txt](build-and-archive.txt). The locally signed archive is not notarized.

## Live laptop checks

Host: macOS 27.0.1 (26A434), Apple Silicon. Development tools: Xcode 27.3 beta with macOS 27.3 SDK. Local verification uses an Apple Development signed helper with Automation entitlements. This is not a notarized public release.

The first read found 3,425 track IDs. It exposed Music's sparse `playedDate` response: only 1,193 values were returned for those IDs. The reader now joins optional dates by stable track IDs, with per-track fallback, and queries each optional date only for the source that needs it.

The live read-only probe samples at most five artworks, prioritizing cloud tracks. It records counts only; it never retains account names, playlist names, track IDs, titles, audio paths or audio content. A cloud track with no local audio location and readable artwork is a distinct acceptance check from merely seeing covers in Music.

During this verification, the desktop tool reported: “The Mac is locked and automatic unlock could not unlock it.” A request to unlock was sent; no subsequent live UI operation was attempted while waiting. Real artwork export, all-source UI checks, and the actual system-host preview remain pending desktop access. Generated fixture screenshots are not live Apple Music evidence.

## Scope of proof

Offline injected-provider tests do not prove Music authorization or live library behavior. A companion preview does not prove the actual system screensaver host. System Settings Preview does not prove idle activation, locking/unlocking, sleeping/waking, or every display configuration. Results below must distinguish each check.
