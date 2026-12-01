# Swift migration verification

This PR implements the [Swift migration plan](../../docs/swift-migration-plan.md):
a production SwiftUI settings companion, a MainActor observable workflow and a
typed, independently tested Swift core. The AppKit/Core Animation saver, Music
scripting adapter and legacy persistence/Keychain remain deliberate compatibility
boundaries. This is not a claim that every source file has been rewritten in Swift.

The verified application and test source is commit `aaff5b91660ee2af4fa0adcba23be1471d65cba0`.
Exact source hashes and toolchain details for that migration checkpoint are
recorded in [verification.json](verification.json). The subsequent system Options
launcher change has its own [implementation and verification receipt](../options-launcher/README.md).

## Results

| Check | Result |
| --- | --- |
| Swift core | 24 Swift Testing functions passed, including parameterized cases |
| Retained provider, storage, cache, renderer and native UI suites | 2,220 assertions passed |
| New production Swift model and hosting-controller fixture | 54 assertions passed |
| Debug and Release builds | Both products built successfully |
| Extracted Release ZIP | Both strict local signatures, arm64 binaries, licenses and credits verified |
| Target isolation | Swift settings controller and Music reader in companion only; saver has no SwiftUI dependency or Automation entitlement |

No Swift or Objective-C compiler warnings were reported. Xcode emitted its metadata
extraction notice because the companion has no AppIntents framework dependency.
The local archive is ad-hoc signed; this PR did not upload or notarize a new build,
change the published 1.5.0 ZIP, or update the Homebrew cask.

## Commands and receipts

```sh
./scripts/verify-swift-migration.sh
./tests/swift-companion-tests.sh
```

The complete workflow passed. The Music orchestration fixtures were subsequently
expanded and the affected companion suite rerun to its final 54-assertion result.
Those reports describe the migration checkpoint above. Later production changes and
their verification are recorded in the separate Options launcher receipt. Reports
are retained here without rewriting the earlier release's evidence:

- [Complete workflow result](workflow-results.txt)
- [Swift core tests](swift-core-tests.txt)
- [Compatibility suite counts](compatibility-tests.txt)
- [New companion assertions](swift-companion-tests.txt)
- [Package and target validation](package-validation.txt)

## What the new companion fixture establishes

The fixture constructs the actual Swift model and `NSHostingView` controller with
isolated DEBUG storage, labelled local artwork and injected metadata/authentication
callbacks. Its preview is the real AppKit collection-view renderer. Checks cover:

- First-launch construction, cached artwork delivery, hidden empty state and
  preview geometry at 1000×730 and 920×700.
- All 11 supported source identities and rejection of reserved mode 5.
- Source switching, synchronous cancellation and rejection of late callbacks.
- Source-owned offline saves, preserved provider timestamps, private 0600
  snapshots, excluded credentials and persistence-error recovery.
- Waiting for an uncached source's own artwork before saving, close and reopen.
- Spotify PKCE/callback orchestration, invalid callback rejection, renderer
  progress during sign-in, imported settings during a pending token exchange,
  synchronous browser cancellation callbacks and late callbacks after close.
- Music playlist loading before artwork, typed deduplication of malformed/catalog
  records, saved-playlist retention, catalog reuse, album-limit source identity,
  failure cooldown, explicit retry and rejection of cancelled catalog results.

The Music fixture uses an inert datasource through the adapter's designated
initializer. No Music Apple Events, real HTTP requests, live account authentication
or personal settings/Keychain access are part of these tests.

Two defects found by these checks were fixed before delivery: programmatic
`NSWindowController` startup needed an explicit construction flag, and importing
settings needed to invalidate authentication before cancellation callbacks could
run. Renderer progress also cannot overwrite the authentication activity state.

## Remaining manual acceptance

The computer-use tool reported the Mac locked during the attempted interactive
inspection. Actual desktop interaction, visual inspection of the compositor's
complete window and accessibility navigation therefore remain pending. The local
`cacheDisplay` diagnostic was compositor-incomplete and is deliberately not
published as visual proof.

Live Spotify/Music access and the installed system screensaver were not rerun for
this branch. Existing live results remain dated evidence for the earlier release,
not proof of a new build's acceptance. Before releasing this migration, repeat the
interactive settings flows and applicable live service/host checks in the plan.
