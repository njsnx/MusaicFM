# Music settings, source reuse and animation verification

This work is stacked on the Apple Music support PR. It replaces the three inconsistent service forms with one service selector, one active source form and shared refresh/cancel/status controls. A resizable album wall is the visual focus.

## Native settings

The real native controller and temporary storage are exercised with injected providers. The first completed design pass passed 32 new UI assertions, 37 Apple Music compatibility assertions and 37 base preferences assertions. These fixture results predate the later cache and transition additions; final totals are recorded below after the complete build.

The [live screenshot](live-apple-music-settings.png) shows 96 real Apple Music album records from this laptop, with the new service icons and the five-to-ten change range. It is a companion preview, not a system-host screenshot.

## Batch animation

The initial batch renderer passed 50 assertions checking actual visible pixels/cover URLs and 98 existing renderer assertions. Live review then found avoidable duplicates after several batches. A regression reproduced the problem: a 28-tile wall with 96 available covers fell to 19 unique images after one ten-tile update. Replacement selection now prefers unused covers while retaining a different-cover fallback for saturated or small libraries. Final diversity and transition results remain to be recorded.

## Source cache

Acceptance requires zero provider requests when rapidly revisiting fresh sources, one refresh after expiry, explicit Refresh bypass, cancellation/source guards, and no timestamps warmed by presentation-only saves. Cached provider errors must not create automatic retry storms. Credentials and cached source history must remain outside the screensaver snapshot.

## System host

The existing installed saver and test variants share Objective-C class names. A separately named bundle alone is insufficient isolation: the system host can load an older class and show the older snapshot. The development host build prefixes project classes, nib names/classes and category selectors, and logs the actual loaded class images. The existing installation is preserved. Host acceptance must match the intended loaded binary and the isolated 96-artwork/four-row snapshot.

Another active MusaicFM chat is using System Settings for acceptance. This task pauses its own System Settings actions while continuing isolated code/build/test work, to avoid changing that test's selection.
