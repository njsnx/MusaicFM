# Music settings, source reuse and animation verification

This change is stacked on the Apple Music support PR. Version **1.5.0 (17)** gives Last.fm, Spotify and Apple Music the same service selector, active source form, refresh/cancel controls and status area. The large preview uses the actual screensaver renderer. Service icon sources are recorded in [brand assets](../../docs/brand-assets.md).

## Installed app on this Mac

The normal Release preferences app was freshly installed and opened on 1 December 2026. The [installed Spotify settings screenshot](installed-spotify-settings.png) shows the connected service, saved artwork and the new animation controls. Apple Music's All albums source returned **96 albums**, shown in the [installed Apple Music preview](installed-flip-preview.png). Spotify remained connected and returned **125 liked-song album records** after installation. Returning quickly between these sources showed **Saved artwork**, without starting another provider read; see the [cache validation](installed-cache-validation.txt).

The final saved configuration is Spotify, five rows, a two-second interval, five-to-ten changes and Random mix. The style selector supports Random mix, Crossfade, Flip, Slide left/right/up/down, and a custom selection of animations. Flip was selected in the live companion preview, then Random mix was restored. The Apple Music screenshot shows a ready wall with Flip selected; it does not establish the flip's mid-animation appearance. These app screenshots show the companion preview, separately from the system-host check below.

![Freshly installed settings with real Spotify artwork](installed-spotify-settings.png)

## Automated verification

The final implementation passed **2,220 assertions with zero failures**. Debug and Release builds completed without warnings or errors.

| Suite | Assertions |
| --- | ---: |
| Provider and manager | 495 |
| Base preferences and storage | 290 |
| Apple Music preferences | 191 |
| Apple Music provider | 184 |
| Apple Music artwork cache | 127 |
| Batch preferences | 146 |
| Source cache | 119 |
| Independent source-cache review | 60 |
| [Batch renderer](batch-renderer-tests.txt) | 75 |
| [Base renderer](base-renderer-tests.txt) | 98 |
| [Transitions](transition-tests.txt) | 81 |
| [Cache renderer](cache-renderer-tests.txt) | 139 |
| [Native settings](native-ui-tests.txt) | 56 |
| [Apple Music UI compatibility](apple-ui-compatibility/native-ui-tests.txt) | 38 |
| [Base UI and Spotify callback compatibility](base-ui-compatibility/preferences-ui-tests.txt) | 121 |

The fixture suites use temporary settings, injected providers and labelled artwork. They do not authenticate live accounts or establish system-host behavior.

## Batch changes and transitions

Each interval chooses a count within the configured range, then changes that many distinct visible tiles. Counts are bounded to 1–50 and capped by the visible tile count. Replacements prefer artwork not already on the wall; saturated or small libraries retain a different-cover fallback, and one distinct cover remains static.

A regression reproduced avoidable duplicates: a 28-tile wall with 96 available covers fell to 19 unique images after one ten-tile update. The corrected renderer retained 28 unique covers through four batches. Tests also cover failed image loads, cancellation, resizing and renderer shutdown.

Slides move the outgoing and incoming covers together inside the tile's clipping bounds. Presentation-layer pixel checks verified opaque cover coverage, clipping and midpoint composition for slides and crossfade. Flip tests verify its presentation transform and cleanup; the software renderInContext path does not reproduce the compositor's 3D flip, so its pixels are not treated as proof of that effect. Multi-tile batches receive distinct randomized offsets below 0.25 seconds. Reduce Motion applies changes without animated movement or stagger.

## Source cache

Successful source results are reused for **15 minutes**, keyed by the complete source selection, including mode, query, library/playlist and album limit. Explicit Refresh bypasses reuse. Automatic failures have a **60-second retry delay**; cancellation does not populate that cooldown. Cold selections are debounced, and choosing an already-busy source does not duplicate its request.

Tests cover fresh and expired entries, explicit refresh, exact source matching, source-change cancellation, stale completions and presentation-only saves. Cache hits and animation changes do not move the original fetch timestamp forward. Spotify account changes invalidate its source history. Music playlist discovery has the same reuse and failure-delay policy.

The bounded source history remains private to the companion. Credentials and source history are excluded from the settings snapshot consumed by the saver. File ownership, permissions and artwork digest checks are exercised, along with corrupt timestamps and conditional persistence rollback.

## Fresh installation and system-host scope

The previous preferences app and four old saver/test copies were backed up before replacement. The final installation contains one user-visible **MusaicFM.saver**, plus the normal **MusaicFMPreferences.app**, both version 1.5.0 (17), locally signed for this Mac. Development probe overrides are absent from the installed app. The existing Spotify connection was preserved in Keychain, 175 local artwork files were migrated, and the original fetch timestamps were retained.

The [final installation validation](final-install-validation.txt) records strict signature verification and matching executable UUIDs between the installed app/saver, final Release build and ZIP. Both running legacy screensaver hosts mapped the current installed saver inode. The full-size host logged **96 artworks at 1512 × 982** at 16:55:57. System Settings showed one MusaicFM entry selected, with real artwork visible in its preview: [screensaver settings evidence](installed-system-settings-sheet.png).

Earlier full-screen acceptance for the underlying Apple Music support is recorded in [the Apple Music evidence](../apple-music/README.md). The final 1.5.0 check establishes the installed module loaded in the system host and rendered its saved artwork; unattended idle activation and lock-screen operation were not separately exercised in this final pass.
