# MusaicFM Swift migration

## Objective and baseline

Make the companion app easier to extend and verify with typed Swift domain models,
compiler-checked state isolation and a SwiftUI settings interface. Preserve the
behaviour and installed-user contracts of the released 1.5.0 (17) app. The baseline
is `e9860f7`, which includes the published release's source and release tooling.

This is an incremental migration, following Apple's
[Objective-C migration guidance](https://developer.apple.com/documentation/swift/migrating-your-objective-c-code-to-swift).
The destination for this PR is a production SwiftUI companion and a reusable Swift
core. The AppKit/Core Animation saver, Music scripting adapter, Keychain access and
secure legacy persistence remain compatibility boundaries. Replacing those tested
boundaries merely to change their implementation language is a separate decision,
with its own acceptance gates below.

## Contracts that must survive

- Keep both bundle identifiers, the saver principal class, companion entry point,
  Automation entitlement and Music permission description.
- Keep the existing Keychain service/account and Spotify PKCE registration and
  redirect URI. No credentials enter the shared snapshot, logs or test fixtures.
- Read existing secure archives and preserve the private shared snapshot's schema,
  source ownership, atomic writes and 0700-directory/0600-file permissions.
- Retain mode values 0...11, including handling the reserved Spotify mode, source
  identifiers, playlist identity, 15-minute successful-result freshness and failure
  cooldown. Saving layout must not refresh a source's age.
- Preserve all three services, all six Apple Music sources, Last.fm periods and
  owned-key editing, Spotify system-browser authentication and sign-out.
- Preserve refresh/cancel/progress, stale-result rejection, offline layout saves,
  the source-matching rule before Save Settings, and reopening after closure.
- Preserve rows, delay, change-count range, all six transitions, custom transition
  mixes and Reduce Motion. The settings preview uses the actual saver renderer.
- Keep released tags and ZIPs immutable. This PR does not publish another binary.

## Implementation sequence

### 1. Establish an isolated baseline

Create `codex/swift-migration` in a separate checkout. Build the unchanged Debug
products and retain the existing fixture/native test receipts. Record the exact
toolchain and keep all generated outputs under ignored `build/`.

### 2. Introduce a typed Swift core

Create a local `MusaicCore` Swift package in Swift 6 mode, with no UI or credential
storage dependency. Model services, source modes, validated artwork settings and
transition masks with stable raw values. Move reusable Spotify callback validation
and PKCE generation into this module. Use it from the production companion, rather
than leaving a parallel, unused model layer.

Add Swift Testing coverage for raw-value compatibility, invalid persisted values,
source identity, configuration bounds, transition masks, PKCE vectors and malformed
or untrusted authentication callbacks. Tests use deterministic fixtures and no live
accounts or personal settings.

### 3. Migrate companion state and UI

Replace the companion's production settings-controller route with a Swift
`NSWindowController` hosting SwiftUI. Retain the existing nib-owned application
delegate and menus, so opening, reopening and importing settings stay compatible.

Use a `@MainActor @Observable` model with explicit refresh, authentication and save
lifetimes. Adapt callback-based providers at the boundary; cooperative cancellation
and operation identity must prevent superseded results from changing the selection
or saving artwork from another source. Blocking Music scripting stays on its
controlled provider queue, outside Swift's cooperative executor.

Split the interface into service selection, provider controls, the real AppKit
artwork preview, layout controls and transition selection. Preserve the existing
product hierarchy and service branding. Provide labels and keyboard-accessible
controls, and allow the window's layout to adapt without hiding required actions.

### 4. Integrate both language environments

Link `MusaicCore` and the new Swift files into the companion target only. Keep the
saver independent of SwiftUI and Music credentials. Use a narrowly scoped bridging
header and the generated Swift interface for the application delegate.

Keep the old AppKit controller as a compatibility regression reference and for
non-system-host configuration. Apple's saver host receives a small Options launcher
sheet that opens the installed companion instead. Its tests are not evidence that the new
SwiftUI interface works; add separate model/hosting acceptance for that interface.
Update native fixture link scripts to handle Swift objects and package/runtime
linkage, while still linking the exact current helper objects.

### 5. Validate compatibility and user-visible behaviour

Build Debug and Release, verify packaged signatures, architectures, license files
and target isolation. Run the Swift core suite and the existing provider, storage,
cache, renderer, transition and native UI suites. Keep newly generated reports
separate from dated historical evidence.

Exercise the new companion with isolated settings and labelled fixture artwork:
service/source selection, cancellation and supersession, layout changes, custom
transitions, persistence failure and save/reopen. Inspect actual rendered windows
at the supported minimum and normal sizes. Test menus and settings import through
the production controller. Existing live provider and host checks remain historical
unless repeated against this build; report those limits explicitly.

### 6. Review and deliver

Run an independent review focused on behavioural drift, auth validation, storage
compatibility, stale asynchronous work and target membership. Fix confirmed issues
and repeat the affected checks. Commit coherent changes, push the branch and open a
new PR against `master`. The PR must explain concrete improvements, tests and any
remaining acceptance limits. Leave all working trees clean.

## Subsequent migrations and their gates

The following work is deliberately outside this PR's production boundary, rather
than an implied claim that the app is already entirely Swift:

| Component | Gate before replacing it |
| --- | --- |
| Music scripting adapter | Match permissions, timeouts, cancellation, six source definitions, playlist/library identity and artwork extraction on a real Music library. |
| Archive/Keychain persistence | Cross-read old/new archives, preserve credential identities and failure semantics, and prove snapshot privacy/permissions across the actual saver host. |
| Saver renderer | Match geometry, caching, transitions, teardown and Reduce Motion; measure frame behaviour, CPU and memory; repeat full-screen, idle/lock, sleep/wake and multiple-display checks. |
| Remaining legacy settings controller | Retire only after the new UI has equivalent acceptance coverage and the remaining saver configuration entry point is resolved. |

There is no assumed performance improvement from the language change. Renderer
changes need measured evidence. A later pure-Swift implementation can use the same
AppKit/ScreenSaver interfaces, fixtures and persisted contracts established here.

## Completion record

Implementation, test counts, screenshots and known limits are recorded under
`evidence/swift-migration/` when verification is complete. The later Options launcher
has a separate receipt under `evidence/options-launcher/`. Check the PR and those
receipts for achieved status; this plan is the acceptance specification.
