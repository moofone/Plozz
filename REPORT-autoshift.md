# Automatic guide shift: audit report

Base: snapshot of glass-integrate (03:46 build). Nothing committed or staged. No simulator app use (tests ran through `tools/run-tests.sh`'s unit-test host).

## Cases
| # | Case | Result | Test |
|---|------|--------|------|
| 1 | Shift deferred during navigation (8 s idle), focus kept, ended→current programme, row unchanged, no jump during defer | PASS (already correct; model holds `guideWindowStart`, so the view's anchor doesn't move) | `testTheWindowDoesNotMoveUnderAnActivePress`, `testAnAdvanceDeferredTwiceStillLandsOnTheCurrentSlot`, `testADeferredAdvanceWakesWhenTheGuideGoesIdle`, `testAnEndedFocusedProgrammeMovesToTheChannelsCurrentOne`, `testATickNeverMovesFocusWhileTheWindowIsHeld` |
| 2 | Overlay open (panel/tray/menu/player) | FIXED. `syncGuideClock` held the window while any `glassPresentation` was up, so the guide beneath never updated. The hold is removed. Focus is still only moved by `refocusIfProgramLeftWindow`, which acts only while a guide programme holds confirmed focus, so it doesn't steal focus from an overlay; clock reads of `model.now` roll the panel's Now/Upcoming. | Logic is view-side: covered by existing clock tests + build; **needs sim confirmation** |
| 3 | Scrolled right (offset > 0) | FIXED. Previously the window never shifted when `timelineOffset > 0` (stale anchor). New `LiveTVGuideClock.timelineAfterShift` keeps the left-edge moment fixed (anchor moves, offset gives back the same distance, clamped at 0); applied in `LiveTVPrototypeBrowse.shiftScrolledTimeline` with 0.35 s ease (none under reduced motion or when catching up > 1 slot). guideOffset ≠ 0 (another day) is left alone. | `testAShiftKeepsTheVisibleTimeWhenTheGuideIsScrolledRight`, `testAShiftThatOutrunsTheScrollClampsToTheNewWindowStart`, `testAnUnscrolledGuideShiftsItsAnchorOnly`, `testAShiftKeepsTheLeftEdgeMomentAtBothTokens` (1080p + 4K) |
| 4 | Foreground/tab return after 40+ min | PASS: one `synchronizeClock` + `alignGuideWindowToNow`, no animation, window = current slot; second sync is a no-op. | `testReturningAfterFortyMinutesRecomputesEverythingInOnePass`, `testAStaleClockOrACrossedSlotCatchesUpBeforeTheGuideShows` |
| 5 | Midnight / DST / time zone | FIXED. `windowStart` floored on the epoch, so :00/:30 was wrong in quarter-hour zones (Kathmandu, Chatham). Now floors on the zone's wall clock (`TimeZone.autoupdatingCurrent`, injectable). The view now also catches up on `NSSystemTimeZoneDidChange` and `UIApplication.significantTimeChangeNotification` (before, only within ≤ 30 s via the tick). | `testTheWindowStartFloorsToTheLocalHalfHourInAQuarterHourZone`, `testTheWindowStartFollowsAZoneChange`, `testTheShortDayOfTheSpringTransitionHasNoMissingOrDuplicateSlot` (46 slots), `testTheLongDayOfTheAutumnTransitionHasEverySlotOnce` (50), `testMidnightAdvancesTheWindowToTheNewDay` |
| 6 | 4K (180 min) and 1080p (120 min); reduced motion | PASS/FIXED: the new scrolled shift is tested at both tokens; reduced motion applies without animation in both the existing `applyGuideWindow` and the new path. Existing `LiveTVGuideClockViewTests` cover the tokens' window minutes. | see case 3 |
| 7 | Performance | PASS. One `synchronizeClock` shift on the model, with an injected clock: ~0.008 ms at 600 channels, ~0.011 ms at 56,000 (simulator host); `catalogRevision` unchanged, so no lineup rebuild. Asserted < 8 ms. | `testOneShiftIsCheapForSixHundredAndFiftySixThousandChannels` |

## Files changed (by this lane)
- `Sources/FeatureLiveTVCore/LiveTVGuideClock.swift`: zone-aware `windowStart`/`nextSlotBoundary`; `timelineAfterShift`.
- `Sources/FeatureLiveTV/LiveTVPrototypeBrowse.swift`: `.onChange(of: model.guideWindowStart)` + `shiftScrolledTimeline` (kept clear of tag/filter/quick-menu code).
- `Sources/FeatureLiveTV/LiveTVPrototypeView.swift`: removed the overlay hold in `syncGuideClock`; time-zone/significant-time `onReceive` handlers.
- `Tests/FeatureLiveTVCoreTests/LiveTVGuideClockTests.swift`, `Tests/FeatureLiveTVTests/LiveTVGuideClockViewTests.swift`: new tests above.
- `REPORT-autoshift.md`.
(The rest of the worktree's modified/untracked files are the unchanged glass-integrate snapshot.)

## Validation
- `tools/run-tests.sh FeatureLiveTVCoreTests FeatureLiveTVTests`: passed, 1253/1264, 0 failed, 11 skipped (pre-existing skips).
- `tools/generate-project.sh`, then `tools/with-apple-build-lease.sh plozz/autoshift-build -- xcodebuild build` for `Plozz` (tvOS Simulator) and `PlozziOS` (iOS Simulator): BUILD SUCCEEDED both. After these builds I removed a temporary perf-print hook from the test (a deletion only); the test target was not re-run after that edit.

## New strings
None.

## Open risks
- Cases 2 and 3 are view behaviour that I could not exercise without the sim: whether a tvOS overlay keeps `confirmedFocus` nil (so no focus steal) and that the animated anchor + offset change reads as stationary. Confirm in the sim: open the right panel at :29:50 and watch the guide beneath advance; scroll right and cross :30.
- Perf figure measures the model's shift, not SwiftUI's layout of the visible rows on the main thread.
- Cases 1 and 4 were already correct; no code changed for them.
