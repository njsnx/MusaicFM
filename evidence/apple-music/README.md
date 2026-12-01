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

Desktop access returned on 1 December 2026. The signed helper read **3,425 tracks, 1,605 album groups and 35 playlists**, including **3,197 cloud-status tracks**. All five cloud-first artwork samples were readable. Audio locations were unsupported/unknown for all five; this does not prove that those individual tracks have no local audio.

Selecting All albums with a 100-album limit exported **96 usable album records** and displayed their real covers in the companion. Four groups had no usable artwork. The immutable cache contained 94 distinct JPEG files because identical artwork content shares a file. [Real companion screenshot](live-library-preferences.png) · [Counts-only probe](live-library-probe.json).

Recently Played exposed another live failure. Independent ScriptingBridge providers now use private application contexts so playlist discovery cannot replace another scan's event delegate. Sparse optional-date fallbacks also resolve each candidate once. The updated mode-11 probe completed successfully in **31.2 seconds**, reading **1,232 played candidates / 1,193 bulk date values**, with **399 qualifying tracks across 46 albums** in the last 90 days. All five sampled artworks were readable. [Sanitized diagnostic report](live-recent-played-probe.json). This is a live provider read; the updated Recently Played UI export still needs separate verification.

The All albums snapshot is saved. Actual system-host Preview remains pending discovery of the separately named development saver; a companion screenshot is not system-host evidence.

## Scope of proof

Offline injected-provider tests do not prove Music authorization or live library behavior. A companion preview does not prove the actual system screensaver host. System Settings Preview does not prove idle activation, locking/unlocking, sleeping/waking, or every display configuration. Results below must distinguish each check.
