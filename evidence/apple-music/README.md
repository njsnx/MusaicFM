# Apple Music verification

This page preserves the feature's development and PR checks. The subsequent Developer ID signed, Apple-notarized **1.5.0 (17)** publication is recorded in the [release evidence](../releases/1.5.0/README.md); it does not change the runtime scope of the earlier checks below.

This feature builds on the merged macOS 27 compatibility and Spotify fixes from PR #1. The helper reads the personal Music library and exports artwork into a private cache. The system screensaver consumes the saved snapshot without sending Music Apple Events.

## Offline validation

Tests inject provider responses and use private temporary settings and generated artwork. They do not read the personal Music library, personal defaults, credentials, or network services.

- `tests/apple-music-provider-tests.sh`: library/playlist identity, favourites, recent-date windows, album deduplication, sparse optional fields, cloud artwork, cancellation, main-thread completion, and stale-source rejection.
- `scripts/apple-music-cache-tests.sh`: normalization, corrupt/oversized input, metadata stripping, cache bounds, immutable publication, concurrency, owner/permission checks, and symlink rejection.
- `tests/apple-music-preferences-tests.sh`: all six source modes, archive/snapshot round trips, provenance, limits, backward compatibility, and cross-provider sign-out boundaries.
- `tests/apple-music-ui-tests.sh`: native controls, layout, playlist IDs, progress/cancellation, denied access, source changes, and window-close safety.
- Existing provider, preferences, renderer and native preferences suites cover compatibility with Last.fm and Spotify and host snapshot loading.

Latest feature-suite results: **184 provider + 127 cache + 191 Apple Music settings + 37 native Apple Music UI assertions**, all passing. Current regression results are recorded in the isolated-validation section below. The two active-scan source/limit assertions failed before the selection-capture fix and passed after it.

An earlier isolated checkout of code commit `033ad26b9d490f882d21f8a77b8cbe2d52b0ebd7` built both Debug and Release products without warnings/errors. That historical run used **149 provider assertions** and **37 original native preferences assertions**, with **37 Apple Music native assertions**; its total across the eight suites was **1,398 assertions, zero failures**. The unpacked Release ZIP passed strict signature validation for both arm64 bundles; Music Automation entitlements were present only in the helper, and the provider class was absent from the saver. See the historical [build-and-archive.txt](build-and-archive.txt). The locally signed archive was not notarized.

## Earlier live laptop checks through `9172f1e`

Host: macOS 27.0.1 (26A434), Apple Silicon. Development tools: Xcode 27.3 beta with macOS 27.3 SDK. Local verification uses an Apple Development signed helper with Automation entitlements. This is not a notarized public release.

The first read found 3,425 track IDs. It exposed Music's sparse `playedDate` response: only 1,193 values were returned for those IDs. The reader now joins optional dates by stable track IDs, with per-track fallback, and queries each optional date only for the source that needs it.

The live read-only probe samples at most five artworks, prioritizing cloud tracks. It records counts only; it never retains account names, playlist names, track IDs, titles, audio paths or audio content. A cloud track with no local audio location and readable artwork is a distinct acceptance check from merely seeing covers in Music.

Desktop access returned on 1 December 2026. The signed helper read **3,425 tracks, 1,605 album groups and 35 playlists**, including **3,197 cloud-status tracks**. All five cloud-first artwork samples were readable. Audio locations were unsupported/unknown for all five; this does not prove that those individual tracks have no local audio.

Selecting All albums with a 100-album limit exported **96 usable album records** and displayed their real covers in the companion. Four groups had no usable artwork. The immutable cache contained 94 distinct JPEG files because identical artwork content shares a file. [Real companion screenshot](live-library-preferences.png) · [Counts-only probe](live-library-probe.json).

Recently Played exposed another live failure. Independent ScriptingBridge providers now use private application contexts so playlist discovery cannot replace another scan's event delegate. Sparse optional-date fallbacks also resolve each candidate once. The updated mode-11 probe completed successfully in **31.2 seconds**, reading **1,232 played candidates / 1,193 bulk date values**, with **399 qualifying tracks across 46 albums** in the last 90 days. All five sampled artworks were readable. [Sanitized diagnostic report](live-recent-played-probe.json). This established a live provider read; it did not establish the updated Recently Played UI export.

The All albums snapshot was saved. Actual system-host Preview was still pending discovery of the separately named development saver; a companion screenshot is not system-host evidence.

## Current isolated PR #2 validation

On **1 December 2026**, code commit `3d571e1` (the `4ea4cde` integration plus the tested progress wording correction from tracks to albums) included the current master/Spotify fixes. Both Debug and Release products built without compiler warnings. All eight suites passed, totaling **1,517 assertions with zero failures**:

| Suite | Passing assertions |
| --- | ---: |
| Apple Music provider | 184 |
| Artwork cache | 127 |
| Apple Music settings | 191 |
| Native Apple Music UI | 37 |
| Manager/provider regression | 469 |
| Base preferences | 290 |
| Renderer | 98 |
| Base native preferences UI, including Spotify callback regressions | 121 |

The current Release ZIP was extracted into a fresh directory. Both products passed strict signature validation. Binary inspection confirmed that the Music reader and ScriptingBridge link are confined to the helper; the saver has neither. The helper's packaged usage text and signed read-only Music entitlements matched the source. This archive is locally ad-hoc signed. See [current package validation](pr2-package-validation.txt) and the [counts-only live acceptance receipt](pr2-live-acceptance.json).

### Live sources and permission

The exact candidate ran as a separately signed acceptance helper. Its first read timed out while the Music Automation permission prompt was unanswered. After the user allowed Music access, retry succeeded. All six modes were then verified in the native companion with a 100-album limit:

| Source | Current live result |
| --- | --- |
| All albums | 100-album limit exported 96 usable records and displayed real covers |
| Favourite albums | 2 real covers |
| Favourite songs | 15 real covers; local-file snapshot and selected source/limit survived helper reopening |
| Selected playlist | 35 real covers; playlist names and identifiers are excluded from this report |
| Recently added | 85 real covers |
| Recently played | Retry completed with 46 real album artworks |

### Cancellation and saved cache

A live Recently Played scan was cancelled. The companion reported that the scan was cancelled and saved settings were unchanged; the previous Recently Added snapshot remained mode `10` with 85 local artwork records. This proves cancellation preserved the last saved snapshot. A separate retry then completed with 46 artworks.

After setting five rows and a six-second delay, Save Settings completed and the helper quit. The saved snapshot retained mode `11`, 46 artworks, five rows, a six-second delay and a 100-album limit. All 46 referenced local artwork files existed with mode `0600`. This establishes the saved export after helper exit, separately from a subsequent relaunch or system-host display.

### System-host preview

The exact candidate's actual system preview passed after System Settings and the stale `legacyScreenSaver` host were quit normally and reopened. `lsof` confirmed that both fresh host processes had only the candidate acceptance saver mapped, with no other MusaicFM module. With the helper still closed after saving mode `11`, the preview rendered the real cached Apple Music wall in five rows. Observations across frames showed flips and changing covers. This establishes candidate rendering from the saved local cache in Apple's system preview, separately from the companion and fixture harness.

### Full-screen confirmation and remaining limits

After the system-host preview, the user ran its full-screen Preview and confirmed: "Covers appeared and animated." This is user-observed live full-screen acceptance on this Mac, separately from the automated fixture checks.

Idle activation and lock/unlock, sleep/wake, reboot and multiple displays remain unverified. The earlier cloud samples had unknown local-audio locations; these live source checks do not establish readable artwork for a confirmed cloud-only track. The six sources, cancellation, persistence, local-cache system preview and manual full-screen animation have passed on this Mac. No notarized release has been published.

## Scope of proof

Offline injected-provider tests do not prove Music authorization or live library behavior. A companion preview does not prove the actual system screensaver host. System Settings Preview does not prove idle activation, locking/unlocking, sleeping/waking, or every display configuration. The historical and current checks above distinguish those levels of proof.
