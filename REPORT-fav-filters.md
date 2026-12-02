# REPORT: favourite filters aligned to the updated mockup

## Changes
- `LiveTVGlassFilterLogic.swift`: the picker title is fixed ("New Favourite Filter" / "Edit Favourite Filter"), as the mockup's `tagSheet`
  (it was the filter's name). Added `actionsTop`/`actionsGap` metrics; `LiveTVGlassFavouriteFiltersPlan.focusID(afterDeleting:from:)`
  (neighbour that took its place, else last, else New; mockup `fx:delok`); hold menu `content(…keeping:)` (after Move Up/Down the menu stays
  open on the same action, Edit if it is gone); the page width is its own 560 (it followed `LiveTVGlassQuickMenuLayout.minWidth`, now 520,
  which is the other lane's file and broke the page's reference size).
- `LiveTVGlassTagPicker.swift`: Save (and Delete when editing) now end the title line, the note sits 24 before them (mockup `tagLayout`).
  New `LiveTVGlassTagPickerActions`; `LiveTVGlassTagPickerControls` gained `showsActions` (Set Up My Channels keeps Apply in its row). Search
  field, chips and offered tags untouched.
- `LiveTVGlassFavouriteFiltersPage.swift`: Move Up/Down keep the hold menu open (mockup); delete from the hold menu lands focus on the neighbour.
- `LiveTVPrototypeView.deleteGlassFilter`: focus returns to the neighbour (was: nothing).
- Tests: `LiveTVGlassFilterLogicTests` (+ focus-after-delete, hold keeping, actions metrics, model-level save new/edit/duplicate/unchanged/blank,
  selected filter after edit and delete, per-profile persistence); `LiveTVGlassFilterScreenHostedTests` picker measurements updated (Save text,
  note, field; thresholds fixed: the panel luma is ~58 so the old `above: 8` probes saw the whole panel).

## Tests actually run
`tools/run-tests.sh FeatureLiveTVTests/LiveTVGlassFilterLogicTests FeatureLiveTVTests/LiveTVGlassFilterScreenHostedTests FeatureLiveTVTests/LiveTVGlassLineupTests`
→ Passed 26/26. Builds: `Plozz` (tvOS Simulator) and `PlozziOS` (iOS Simulator) via the build lease: BUILD SUCCEEDED. No other suites run.

## Checks (code + tests; no simulator launch)
Save new/edit/delete/select/duplicate/blank/unchanged: model tests. Per-profile persistence: model test. Selected after save: create selects
the new filter (existing host code); edit keeps selection. Focus return: page focuses the saved/edited filter, or the neighbour after delete.
One Back: unchanged (`TVBackConsumption.closePanel`); not exercised on a device.

## New strings
"Edit Favourite Filter" (the rest exist).

## Unbacked fields / not done (mockup has them, the app has no data/feature)
- Custom filter **name** box (mockup `tg:name`, `{name}` on saved filters): `LiveTVFavoriteFilter` has no name (derived from tags). Not added.
- Kids' Channels (Kids Profiles row/page, Match, Add Channels, no-name-box variant): no feature in the app.
- Mockup removed the "Find a tag" search ("there's no tag search"); the app keeps it (brief: don't change picker layout/offered tags).
- The tray / quick-menu part ("Edit Favourite Filters" row, filters tray) belongs to the other lane; not touched.

## Ambiguities
- Save/Delete moved to the title line although the brief says not to change picker layout; I read that as the chip grid/tags. Revert is the
  `LiveTVGlassTagPickerActions` block if unwanted.
- Picker opened from the tray: focus return to the tray opener is that lane's code.
- Delete in the picker still has no confirmation (the mockup deletes immediately there too).
