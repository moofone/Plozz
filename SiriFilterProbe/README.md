# Siri Favourite Filter probe

This standalone tvOS app uses two synthetic saved filters, `Kids · French` and `Sports`. It selects a saved filter by exact tag set, regardless of tag order. It does not create filters or access the installed Plozz app or its data. It imports a synthetic XMLTV guide through Plozz’s `LiveTVIndexedCache` into its own sandbox and searches that saved guide without a network request. Its bundle identifier is `com.thatcube.Plozz.SiriFilterProbe` and its display name is **Filter Probe**.

## Simulator

From the worktree root, with Xcode 27.2 selected and a tvOS 27.2 simulator booted:

```sh
SIM='<simulator-udid>'
OUT="$PWD/.build/siri-filter-probe"
ID=com.thatcube.Plozz.SiriFilterProbe
LOCK=SiriFilterProbe/SiriFilterProbe.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$LOCK"
cp Package.resolved "$LOCK/Package.resolved"
tools/with-apple-build-lease.sh plozz/siri-filter-probe -- \
  xcodebuild -project SiriFilterProbe/SiriFilterProbe.xcodeproj \
  -scheme SiriFilterProbe -destination "platform=tvOS Simulator,id=$SIM" \
  -derivedDataPath "$OUT/DerivedData" build
xcrun simctl install "$SIM" "$OUT/DerivedData/Build/Products/Debug-appletvsimulator/SiriFilterProbe.app"
DATA=$(xcrun simctl get_app_container "$SIM" "$ID" data)
rm -f "$DATA/Library/Caches/siri-filter-smoke.txt"
xcrun simctl launch --terminate-running-process "$SIM" "$ID" --smoke-filter-intents
```

Check the on-screen report or `Library/Caches/siri-filter-smoke.txt` in the probe data container. The observed result on tvOS 27.2 was `PASS forward=true reverse=true unknown=true unsaved=true shortcut=true`. Xcode also extracted metadata for both intents and the shortcut phrase. The smoke mode directly calls the intent handlers; it does not send anything through system Siri. The Xcode 27.2 tvOS SDK rejected the separate `@AppIntent(.tool)` API (`AppSchemaIntent` has no member `tool`), so the probe uses the public search intent and fixed shortcut instead.

## Cached programme lookup

Type `Star Trek` for a title match on Orbit TV, or `What's on now?` for the programmes airing at the displayed demo clock. Load `Kids · French` and repeat the on-now lookup to see only Mini Télé. Title search uses the existing standalone XMLTV title index; subtitle, account-guide indexing, and general time-phrase support are not part of this probe.

Launch with `--smoke-guide` instead of `--smoke-filter-intents` to check title and on-now results, no-match handling, and filter scoping. The receipt is `Library/Caches/siri-guide-smoke.txt`. On the first import it reports `reopened=false`; after terminating and relaunching it reports `reopened=true` if the saved guide was reused. Neither run tests spoken routing or performance at production scale.

## Foreground check on a physical Apple TV

Use a development-signed run of the standalone target on a paired Apple TV. Record the device, tvOS build, Siri language and whether Siri AI is enabled. Start with the mock guide on screen, the search field **not** active, and `Selected: My Channels`. Reset the selection before each row.

| Speak this into the Siri Remote | Look for |
|---|---|
| **“Load Kids French filter”** (no app name) | **Bare request passes only if the app changes to `Selected: Kids · French` and shows an intent receipt.** An Apple-generated answer or a simple app launch is not a pass. |
| “Search Filter Probe for French Kids” | The same selection, with a `Search intent` receipt and the supplied search text. |
| “Load Kids French filter in Filter Probe” | The same selection, with an `App Shortcut intent` receipt if Siri routes the fixed shortcut. |
| Activate the probe search field, dictate “Load French Kids favourite filter”, and submit. | The same selection, with a `Search field` receipt. This is the dictation control, not proof of system routing. |

Repeat the app-qualified rows from Home to distinguish foreground from cold routing. If all system rows fail but dictation passes, only dictation is confirmed on that configuration. No physical Apple TV result has been recorded yet.
