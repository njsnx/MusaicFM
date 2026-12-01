# MusaicFM: macOS investigation and repair plan

Historical baseline investigation, before implementation. Current macOS 27 changes and validation are recorded in `../evidence/macos27/README.md`.

Investigated 1 December 2026 against upstream commit `001cff4c7089f2d4afc8f2321420b6e2bbba8a60` (1.2.6).

## Finding

I recommend targeted repairs before a rewrite. The evidence identifies several independent failures: inaccessible configuration on Tahoe, separate preferences stores between the companion app and the screensaver host, unstable rendering/lifecycle code, and provider/data bugs. A successful compile alone does not resolve these; the host and storage gates below must pass before calling the application repaired.

Upstream reports cover Sequoia 15.x and Tahoe 26.x, with the latter matching missing Options and flickering reports. The implementation in this fork now targets macOS 27 only.

Fork: [njsnx/MusaicFM](https://github.com/njsnx/MusaicFM). Local remotes are `origin` (njsnx) and `upstream` (obrhoff). The upstream repository was archived on 14 October 2026. Its last code change/release was the May 2025 memory workaround. [Upstream repository](https://github.com/obrhoff/MusaicFM), [1.2.6 release](https://github.com/obrhoff/MusaicFM/releases/tag/1.2.6).

## How the repository works

The project contains about 1,600 lines of Objective-C headers/implementation plus Interface Builder views and assets. It uses AppKit, ScreenSaver, QuartzCore/CoreImage and WebKit. SDWebImage is its only external package; there is no project-owned backend.

```mermaid
flowchart TD
    Host[macOS screensaver host] --> Saver[MusaicFM.saver / MusaicFMView]
    App[MusaicFMPreferences.app] --> Controller[PreferencesViewController]
    Controller --> Preview[Embedded MusaicFMView preview]
    Controller --> Settings[Preferences / ScreenSaverDefaults]
    Saver --> Settings
    Preview --> Settings
    Saver --> Manager
    Preview --> Manager
    Manager --> Factory[Factory creates HTTPS requests]
    Factory --> APIs[Spotify Accounts + Web API / Last.fm]
    APIs --> Parser[Parser creates Artwork records]
    Parser --> Cache[Archived artwork metadata]
    Parser --> Wall[NSCollectionView + MusaicItem]
    Wall --> Images[SDWebImage image download/cache]
```

The Settings node represents a common API/domain name, not proof of a shared physical store across processes/containers.

| Component | Responsibility and important detail |
| --- | --- |
| `MusaicFM/Info.plist`, `MusaicFMView` | `.saver` bundle principal class. Creates a layer-backed collection view, loads preferences and fetches artwork metadata during initialization. The settings XIB embeds the same renderer. |
| `MusaicFMPreferences/AppDelegate.m` | Existing standalone app opens the same settings controller as a sheet. It compiles the renderer/networking/model code too. It is a useful foundation for a shipped settings app. |
| `PreferencesViewController.m` | Source selection, rows, delay, Last.fm identity/period, embedded Spotify login and live preview. Done saves preferences. Text/period edits do not themselves refetch preview data. |
| `Preferences.m` | Archives one object under `settings` in `com.obrhoff.musaicfm.preferences` using `ScreenSaverDefaults`. Contains settings, OAuth values and artwork metadata. Loads once per process through `dispatch_once`. |
| `Factory.m` | Builds direct HTTPS requests to Last.fm, Spotify API and Spotify Accounts. Five active modes: Last.fm user albums/tag albums; Spotify saved albums/new releases/liked-song albums. Followed-artists code is incomplete and unused. |
| `Manager.m` | Main-queue URLSession callbacks, provider requests/pagination, Spotify token exchange/refresh, parsing and persistence of the last artwork list. No regular metadata refresh while a view stays alive. |
| `Parser.m`, `Artwork.m` | Converts provider JSON into album/artist/image records and attempts deduplication. Artwork is archived with the settings. |
| `MusaicFMView.m:93–128` | Computes tile geometry, repeats small libraries to fill the wall, shuffles and reloads cells. |
| `MusaicFMView.m:177–199,264–291` | Replaces a random tile with an artwork not currently shown. Successful image completions apply a transition and reset a one-shot timer. The real scheduler is independent of ScreenSaver's frame timer. |
| `MusaicItem.m` / XIB | Image tile and placeholder. Image bytes are cached by SDWebImage separately from the archived URL metadata. |
| `NSBundle+Bundle`, `NSMutableArray+Shuffle` | Resource/localization lookup and shuffle/trim helpers. Resources include English/German/Croatian strings, SVG logos/placeholders and saver thumbnails. |
| Xcode project | Two targets, differing old marketing/build versions, original maintainer signing settings, deployment target 10.12, SDWebImage `5.19.1..<6`. The saver scheme is tracked; the preferences scheme and package resolution were not tracked under the broad shared-data ignore rule. |

## Upstream compatibility evidence

| Evidence | What it establishes | Limit |
| --- | --- | --- |
| [Issue #58](https://github.com/obrhoff/MusaicFM/issues/58), opened 17 June 2025 | Options missing on macOS 26. Maintainer later could not resolve it and reported other savers affected. | Does not identify why an individual installation is blank. |
| [Companion-app workaround](https://github.com/obrhoff/MusaicFM/issues/58#issuecomment-4322871362), [later correction](https://github.com/obrhoff/MusaicFM/issues/58#issuecomment-5833964382) | Existing preferences app can configure the saver, but users report needing to copy ByHost preferences into the legacy host container after every settings change, even for per-user installs. | Community workaround, not an independently verified or durable storage design. |
| [Flicker report](https://github.com/obrhoff/MusaicFM/issues/58#issuecomment-5032156394) and following replies | Flashing/empty wall reported after 26.5.2, separately from missing Options. | Source-level trigger below is proven; this OS-specific causal link is not. |
| [Issue #53](https://github.com/obrhoff/MusaicFM/issues/53), [resolution](https://github.com/obrhoff/MusaicFM/issues/53#issuecomment-2800022099), [#59](https://github.com/obrhoff/MusaicFM/issues/59) | Some 15.x failures had working configuration previews but blank real savers. Restarting the host resolved one; another worked on a new Mac with the same OS. | Consistent with stale host/preferences state, not proof all 15.x failures share a cause. |
| [Apple developer forum](https://developer.apple.com/forums/thread/787444) | Developer reports cover duplicate host instances (`FB19201567`), accumulating views/improper stop lifecycle (`FB19204084`) and secondary-display failures (`FB19206021`). DTS acknowledges reports. | These are forum reports/acknowledgements, not a promise of a fix or proof of behaviour on every OS patch. |
| [PR #56](https://github.com/obrhoff/MusaicFM/pull/56) | 1.2.6's memory workaround added process exits on sleep/stop. | It is not comprehensive lifecycle cleanup. |
| [Issue #61](https://github.com/obrhoff/MusaicFM/issues/61) | Spotify New Releases reported stale in November 2025. | Provider restrictions, pagination, persistent state and absent refresh need separate checks. |

## Findings in the code

### A. Whole-wall reload on unchanged layout — reproduced

`MusaicFMView.m:171–175` calls `prepareLayout` on every `layout`. That calls `prepareData:self.totalItems` at line 103. Lines 122–128 shuffle the entire dataset and call `reloadData`, regardless of whether bounds or artwork changed. Repeated layout can therefore trigger fresh assignments, loads and fade animations, including more completion callbacks resetting the timer.

The isolated diagnostic loaded the unchanged compiled saver, replaced fetching/image operations and preferences storage with fixtures, then issued ten unchanged-bounds layouts. It observed **10 reloads and 10 assignment changes**. [Harness](diagnostics/renderer-diagnostics.m), [output](diagnostics/renderer-results.txt).

This confirms unnecessary rendering churn. It does not measure Tahoe's actual callback frequency or prove that this alone causes the reported flashing.

### B. Host lifecycle and animation scheduling — confirmed source defects

- `MusaicFMView.m:229–240` calls `exit(0)` on sleep and a distributed will-stop notification on macOS 14+. This terminates the containing process, potentially with multiple saver views; the same renderer also runs in the settings app.
- There are no custom `startAnimation` / `stopAnimation` methods. The custom timer is invalidated only in `dealloc` or when another image finishes. Retention and asynchronous work can outlive an intended session.
- Lines 268–270 return on image failure before scheduling the next replacement; a failed replacement can stop rotation. Every initial successful tile completion resets the shared timer.
- No generation/represented-URL check prevents a late image completion from overwriting a reused tile. Image operations are not explicitly retained/cancelled by the view.
- `animate` returns when the entire library is already visible, which can legitimately produce a static small-library wall. The random-index exclusion also needs an explicit one-cell case.
- The string-named `"flip"` transition should be compared with a documented layer animation under the real host.

Apple documents start/stop hooks for setting up and releasing animation resources, including calls to the inherited implementation. Host regressions mean cleanup must also be idempotent and tolerate unexpected detach/teardown. [startAnimation](https://developer.apple.com/documentation/screensaver/screensaverview/startanimation()), [stopAnimation](https://developer.apple.com/documentation/screensaver/screensaverview/stopanimation()).

### C. Settings visibility and reload — confirmed source limitation plus upstream reports

`Preferences.m:67–87` uses a shared domain string but loads once per process, with no migration, explicit reload, store handoff or change notifications. A settings-app save cannot update an already-loaded saver singleton. Community reports additionally show the helper and legacy host using separate ByHost locations. Shipping the helper alone is therefore insufficient.

Rows/delay/source enums are blindly decoded. `MusaicFMView.m:95,202–221` divides by rows/item area and uses repeated-addition geometry without finite/nonzero guards. `prepareLayout` computes the outer frame using the previous item size before setting the new one. `PreferencesViewController.m:90` directly indexes five radio buttons with a persisted enum that also contains an unused sixth value. Corrupt/old settings can cause invalid geometry, hangs or an index exception.

### D. Provider handling and persisted data — confirmed source defects

| Defect | Evidence / consequence |
| --- | --- |
| New Releases drops page one | `Manager.m:94–100`: collects `totalResponses`, then parses only later-page `responses`. |
| Small New Releases result never completes | Lines 110–124 submit an empty next-page batch when total ≤50; lines 278–345 have no empty-batch completion. |
| Small saved-albums/liked-songs pages appended twice | Lines 47–75 and 139–168 add the initial response before passing that same accumulated array into a completion that adds it again. |
| Refresh races and unbounded retry | Lines 286–337 refresh per failing request and retry the full batch; simultaneous 401s can duplicate work. Missing refresh token can enter a nil-valued dictionary literal. Rotated refresh tokens are not adopted. |
| HTTP/JSON errors treated as data | Lines 348–364 check transport errors but ignore HTTP status and JSON errors/shapes. Last.fm error dictionaries can produce an empty list and overwrite the cache. |
| Cache fallback is incomplete | `MusaicFMView.m:139–143` uses cached URLs only through failure callbacks. A malformed “successful” response bypasses it; stored URLs also do not guarantee cached image bytes. |
| Equality/hash contract broken | `Artwork.m:33–40` implements URL equality without matching `hash`, so parser NSSet deduplication is unreliable. Reproduced: 102 records remained where 101 distinct URLs were expected. |
| Album name lost on archive round trip | `Artwork.m:19,29` decodes `name` but encodes `album`. Reproduced with album becoming nil while artist/URL survived. |
| Invalid image comparator contract | `Parser.m:19–23` returns boolean rather than a three-way comparison. Inspection confirms the contract problem, but all 120 image-order permutations in the diagnostic selected the expected 300px image; no image-choice failure was reproduced. |

[Data diagnostic](diagnostics/data-diagnostics.m), [output](diagnostics/data-results.txt), [repeat runs](diagnostics/data-repeat-results.txt).

### E. Spotify authentication and current service access — repair risk, not established root cause

The code uses embedded WKWebView login, authorization-code exchange with a bundled client secret, scheme-only callback matching and no PKCE/state (`Factory.m:76–90`, `PreferencesViewController.m:125–133,196–225`, `Manager.m:174–206`). Tokens and authorization code are archived alongside ordinary settings. A desktop binary cannot protect that client secret; Spotify recommends PKCE for such clients. Move authentication into the companion app with browser/system-session login, exact callback and state validation, and Keychain storage. Keychain access from the system-owned saver host must be tested separately: the helper's ability to read an item does not establish that the saver can. If it cannot, authenticated fetching must also move to the companion, with only a non-secret artwork snapshot delivered to the saver through a proven handoff. [Spotify PKCE guidance](https://developer.spotify.com/documentation/web-api/tutorials/code-pkce-flow).

Do not attribute the failure to the 2025 implicit-grant cutoff: this project already uses authorization code. A replacement Spotify registration also needs an access audit: current Development Mode has a Premium-owner requirement and small user allowance, with different endpoint access from extended quota. The March update postponed endpoint changes for existing integrations, so restrictions cannot simply be assumed to have broken MusaicFM's old registration. New Releases access must be checked for the chosen registration. [Quota modes](https://developer.spotify.com/documentation/web-api/concepts/quota-modes), [announcement and postponement](https://developer.spotify.com/blog/2026-02-06-update-on-developer-access-and-platform-security), [migration guide](https://developer.spotify.com/documentation/web-api/tutorials/february-2026-migration-guide).

No authenticated provider calls were made, and the original registration's quota/status is unknown.

## Local verification

Host: macOS 27.0.1, build 26A434, Apple Silicon. Selected toolchain: Xcode 27.3 beta, build 27C5020n / macOS 27.3 SDK. These results are not a macOS 26 host compatibility test.

| Check | Observed result |
| --- | --- |
| Fork/clone | Verified GitHub fork belongs to njsnx and has obrhoff/MusaicFM as parent. Full clone at the investigation commit, upstream remote added. |
| Xcode project/package discovery | Both schemes discovered; SDWebImage resolved to 5.21.7. |
| Unmodified baseline build | Fails before compilation: macOS 10.12 deployment target is outside Xcode 27.3's supported 12.0–27.3 range. |
| Saver Debug build, deployment target overridden to 12.0, signing disabled | **Succeeded**. No tracked project/source edits. |
| Preferences Debug build, same overrides | **Succeeded**. Legacy archiving deprecation warnings remain. |
| Renderer diagnostic | Ten unchanged layouts caused ten reloads/reshuffles; provider/image fetches disabled and settings supplied by a fixture. |
| Data diagnostic | Album round-trip and dedup defects reproduced. Comparator fixture passed. |
| Actual installed saver / lock screen | Not exercised. MusaicFM was absent from the normal per-user and system saver install paths. No saver installed or system configuration changed. |

Full build logs are local under `build/investigation/` (ignored by Git). Diagnostic sources and compact results are retained in this document's `diagnostics/` folder. Runtime code is unchanged; investigation documents/fixtures are local and uncommitted.

Historical baseline commands (run against the investigation commit above). Current supported checks are listed in the repository README:

```sh
mkdir -p build/investigation
xcodebuild -project MusaicFM.xcodeproj -scheme MusaicFM -configuration Debug \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO \
  MACOSX_DEPLOYMENT_TARGET=12.0 build
xcodebuild -project MusaicFM.xcodeproj -scheme MusaicFMPreferences -configuration Debug \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO \
  MACOSX_DEPLOYMENT_TARGET=12.0 build
xcrun clang -fobjc-arc -framework AppKit -framework ScreenSaver \
  docs/diagnostics/renderer-diagnostics.m -o build/investigation/renderer-diagnostics
build/investigation/renderer-diagnostics "$PWD/build/DerivedData/Build/Products/Debug/MusaicFM.saver"
xcrun clang -fobjc-arc -Wno-deprecated-declarations -framework Foundation -framework AppKit \
  -I MusaicFM docs/diagnostics/data-diagnostics.m MusaicFM/Artwork.m MusaicFM/Parser.m \
  -o build/investigation/data-diagnostics
build/investigation/data-diagnostics
```

These are diagnostics that expose current bugs, not a passing regression suite. Data ordering/dedup output can vary with hashing. The 12.0 override makes a local build possible; it is not a decision about supported release versions.

## Repair sequence and acceptance gates

### 1. Establish the build and reproduce the host failure

- Set an intentional supported OS floor, remove maintainer-specific signing assumptions, align app/saver versions, share schemes and pin the tested SDWebImage resolution. Build both products for arm64 and x86_64 where supported.
- Add opt-in, redacted lifecycle/layout/store diagnostics and a deterministic local artwork fixture. Record instance IDs, host identity, preview/full-screen, geometry and start/stop/detach counts; never log OAuth values.
- Reproduce with fixtures in the real legacy host on macOS 26 and current macOS, before mixing provider authentication into the test. Compare unchanged-bounds layout frequency and host instance lifetimes.

**Gate:** repeatable builds of both targets, and host-specific evidence separating renderer failures from missing settings/data. Capture the baseline before removing the process-exit workaround.

### 2. Make configuration usable and prove settings handoff

- Package the existing preferences app as the primary settings entry point; keep the configure sheet for hosts that expose it. Fix preview refresh and persist sign-out immediately.
- Add an explicit validated settings schema, legacy archive migration, range checks, corruption fallback and reload at each session start. Preserve prior user configuration during migration.
- Run a store-location spike in both processes using harmless sentinel settings. Verify the exact container/ByHost path and preference-daemon behaviour for per-user and system installs. Do not assume equal domain strings or an App Group gives a system-owned host access.
- Select the handoff only after that test. The upstream container-copy workaround can inform a narrowly scoped migration/export adapter, with backups, atomic writes, ownership checks and visible errors; it is not yet a proven permanent API. Verify persistence after restart, logout and reboot, and define a reliable live-reload or next-session policy.

**Gate:** a setting changed in the app is read by the real saver after a documented apply/restart flow, without manual plist copying; no loss of existing settings. If access cannot be made reliable through the public saver host, explicitly revisit the architecture rather than claiming the helper fixed it.

### 3. Stabilize rendering and lifecycle

- Separate geometry updates from data updates. Repeated unchanged-bounds layout must not reshuffle/reload. Preserve existing assignments when resizing; update only necessary cells.
- Replace incremental geometry loops with finite, clamped calculations using the new item size. Handle zero bounds, bad rows, very small previews and one-tile layouts.
- Own one scheduler per active view, independent of image success. Stop/cancel on stop/detach, guard late callbacks by session and item identity, retain the previous image on download failure, and restart safely.
- Replace unconditional process exits with view-owned cleanup, then test the known host leak cases. Keep any necessary host workaround isolated and justified by measured results; removing `exit(0)` alone may re-expose Apple's host leak.
- Use a documented animation implementation and bound/downsample image caching if actual resource checks justify it.

**Gate:** unchanged-layout diagnostic reports zero extra reloads; the real host shows stable artwork/rotation, survives repeated start/stop and sleep/wake, and preserves independent displays. Failed downloads neither blank existing tiles nor stop the scheduler.

### 4. Correct providers, persistence and authentication

- Fix empty-batch completion, pagination accumulation and duplicate initial pages. Add fixture checks for 0, 1, 50, 51 and >100 records.
- Validate HTTP status, JSON types and provider errors; handle 401/403/429, Retry-After, cancellation and invalid grants. Use one coordinated refresh with bounded retries and support refresh-token rotation.
- Preserve the last successful artwork snapshot on errors; distinguish a valid empty library from failure. Fix Artwork archive keys/hash and the comparator; migrate old archives safely.
- Move Spotify login to the companion app using PKCE/state and Keychain. Gate that change on a credential-access spike under the real host; ordinary settings migration does not prove Keychain sharing. Choose an owned client registration only after verifying its permitted modes/users. Test saved albums, liked songs and New Releases independently; show an explicit unavailable state if a mode lacks service access.
- Initially keep provider correctness fixes scoped to the existing architecture. If the saver cannot reliably read the required Keychain items, move authenticated fetching to the companion and publish a non-secret artwork snapshot through the proven stage-2 handoff. That requires an explicit companion refresh policy. A durable image snapshot also enables offline startup; do not claim it works until the host can read it.

**Gate:** deterministic pagination/error/refresh fixtures pass; last-good data survives offline/API failures; credential ownership/access or companion-fetch snapshot delivery is proven in the actual host; authenticated provider modes each have live evidence. Rendering acceptance remains independent of service availability.

### 5. Validate distribution and the actual screensaver experience

| Area | Required evidence |
| --- | --- |
| OS/host | Tahoe 26.x plus current macOS; helper preview, System Settings preview where available, actual idle and lock-screen saver. Add Sequoia 15.x if retained in the supported range. |
| Displays | Single/dual display, different scales, primary/secondary display changes and disconnect/reconnect. |
| Lifecycle | At least 20 start/stop cycles, sleep/wake, unlock/relock and host restart; bounded active timers/requests and no continued work after stop. |
| Settings | Fresh install, legacy migration, per-user/system install, changed settings, corrupt data, reboot and app/saver version mismatch. |
| Providers | Both Last.fm modes; every available Spotify mode; small/large library, expired/revoked token, rate limit, malformed response, offline launch and failed image URLs. |
| Distribution | Signed/notarized app and saver, installation/upgrade/uninstall, verified bundle architectures and documented settings entry point. |

**Gate:** configuration and artwork work in the actual host across the matrix. App preview, a successful build and isolated diagnostics are insufficient to claim a fixed release.

## Alternative architecture

The [cjc-dev fork](https://github.com/obrhoff/MusaicFM/compare/master...cjc-dev:master) offers caching/downsampling/refresh ideas but does not resolve the Tahoe settings bridge. Review changes individually rather than merging it as a compatibility fix.

Aerial's [minimal app-extension saver](https://github.com/AerialScreensaver/AppexSaverMinimal) illustrates another hosting route. Its maintainer explicitly identifies that extension API as private/undocumented and subject to change. Keep the public `ScreenSaverView` bundle as the first repair attempt; consider an extension only if measured legacy-host limitations remain blocking and the maintenance/distribution tradeoff is accepted.

The first useful repair milestone is a reproducible build, a usable preferences app with verified handoff, and a stable local-fixture wall in the real host. That milestone can be achieved and assessed before resolving Spotify account access.
