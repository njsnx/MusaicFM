# System Options launcher

The saver now advertises `hasConfigureSheet` in Apple's screensaver host and
returns a small configuration window with **Open MusaicFM Settings** and **Done**.
The launcher uses the public configuration-sheet and `NSWorkspace` application
opening APIs. It does not open an app when macOS queries the saver or window.

The companion remains responsible for source selection, Music access, credentials
and settings editing. The launcher prefers a matching installed companion in
`/Applications`, then the real user's `~/Applications`, then Launch Services.
Running-application substitution is disabled so an installed copy is not silently
replaced by a running development copy with the same bundle identifier.

## Verification

The implementation and tests are in commit `3767ce7e52fc68b323bc44f315f9cf7be20284ea`.
The final full workflow verified source/test commit
`8e0cb1e20460dae61f4817fb4cb9b07b9fb59b38`, which also removes a timing assumption
from the companion close regression's setup.
The test dynamically loads the exact built Debug saver, simulates its read-only
Apple-host path and uses actual `NSWindow` parent/sheet lifecycles with injected
application lookup and opening callbacks. It refuses nonisolated or Release
products before initializing a saver view.

- [Prior-product baseline](baseline-host-contract.txt): 7 assertions, 3 expected
  failures for missing configuration support/window/launcher implementation.
- [Final launcher suite](launcher-tests.txt): 34 assertions, zero failures.
- [Swift companion suite](swift-companion-tests.txt) and
  [two additional repetitions](companion-repeat-results.txt): 54 assertions each,
  zero failures.
- [Complete regression workflow](workflow-results.txt).
- [Development package validation](package-validation.txt).
- [Source and build receipt](verification.json).

The launcher suite covers inert/repeated queries; no legacy settings-controller
allocation or credential reads; explicit opening only; missing-app recovery;
failure/retry; duplicate requests; success; main/background completion; Done during
opening; direct closure; host-driven removal without window closure; reopening;
and rejection of callbacks belonging to earlier presentations. An attached sheet
is ended exactly once before its window is closed.

An intermediate test exposed a real lifecycle defect: directly closing the window
left its parent sheet attached. Done and direct closure now share an idempotent
sheet-ending helper. Additional tests cover the host ending and hiding a sheet
without calling Done and callbacks arriving after a later presentation has opened.

The complete workflow also reruns the 24 Swift core test functions, 2,220 retained
compatibility assertions and 54 Swift companion assertions, plus Debug and Release
builds. These checks use isolated fixture settings and injected callbacks. They do
not launch a real companion or read personal credentials.

## Actual system-panel acceptance

The computer-use tool reported the Mac locked and automatic unlock paused after
physical input. The actual macOS 27 **Options** button, its launcher presentation
and the host's permission to open the installed companion therefore remain
unverified. The fixture proves the public hook and sheet implementation, not that
every macOS version exposes the legacy hook in System Settings.

No installed saver or companion was replaced for this check. The PR remains draft
pending interactive acceptance. No new Homebrew release was published; the existing
Applications-based settings entry point remains available.
