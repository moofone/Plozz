import CoreModels
import XCTest
@testable import FeatureLiveTVCore

/// Logo Sources, Guide Sources and Plays First on Set Up My Channels.
@MainActor
final class LiveTVSourcePriorityTests: XCTestCase {
    private let logoDefault = LiveTVSourcePriorityKind.logo.defaultOrder
    private let guideDefault = LiveTVSourcePriorityKind.guide.defaultOrder

    // MARK: Ordered list

    func testDefaultOrderIsTodaysAndToggleMoveReset() {
        var list = LiveTVSourcePriority()
        XCTAssertEqual(list.shown(defaultOrder: logoDefault).map(\.id), ["tmdb", "wikidata", "guideIcons"])
        XCTAssertTrue(list.isDefaultOrder(defaultOrder: logoDefault))
        list.toggle("tmdb", defaultOrder: logoDefault)
        XCTAssertEqual(list.shown(defaultOrder: logoDefault).first?.isOn, false, "off keeps its place")
        XCTAssertTrue(list.move("guideIcons", by: -1, defaultOrder: logoDefault))
        XCTAssertFalse(list.move("tmdb", by: -1, defaultOrder: logoDefault), "no move past the top")
        XCTAssertEqual(list.shown(defaultOrder: logoDefault).map(\.id), ["tmdb", "guideIcons", "wikidata"])
        list.resetOrder(defaultOrder: logoDefault)
        XCTAssertTrue(list.isDefaultOrder(defaultOrder: logoDefault))
        XCTAssertEqual(list.shown(defaultOrder: logoDefault).first?.isOn, false, "Reset restores the order, not on/off")
    }

    func testTheDefaultListsDescribeTheStandardResolutionOrders() {
        XCTAssertTrue(LiveTVLogoSourceOrder(LiveTVSourcePriority()).isStandard)
        XCTAssertTrue(LiveTVGuideSourceOrder(LiveTVSourcePriority()).isStandard)
        XCTAssertEqual(LiveTVGuideSourceOrder(LiveTVSourcePriority(LiveTVGuideSourceOrder.standard)), .standard)
    }

    // MARK: Plays First

    func testPlaysFirstCyclesProvidersThenRoundRobinThenBestQuality() {
        var plays = LiveTVPlaysFirst()
        let enabled = ["a", "b"]
        var seen: [LiveTVPlaysFirst.Choice?] = [plays.choice(enabled: enabled)]
        for _ in 0..<4 { plays.advance(enabled: enabled); seen.append(plays.choice(enabled: enabled)) }
        XCTAssertEqual(seen, [.provider("a"), .provider("b"), .roundRobin, .bestQuality, .provider("a")])
    }

    func testBestQualityPicksTheSharperStreamAndTiesTakeTurns() {
        let hd = LiveTVPlaysFirstCandidate(providerID: "a", streamID: "1", measuredHeight: 1_080)
        let uhd = LiveTVPlaysFirstCandidate(providerID: "b", streamID: "2", measuredHeight: 2_160)
        let plays = LiveTVPlaysFirst(mode: .bestQuality)
        let both = ["a", "b"]
        XCTAssertEqual(LiveTVPlaysFirstOrdering.order([hd, uhd], setting: plays, enabledProviders: both, lastPlayedProviderID: nil).first?.providerID, "b")
        let same = LiveTVPlaysFirstCandidate(providerID: "b", streamID: "2", measuredHeight: 1_080)
        XCTAssertEqual(LiveTVPlaysFirstOrdering.order([hd, same], setting: plays, enabledProviders: both, lastPlayedProviderID: "a").first?.providerID, "b")
        XCTAssertEqual(LiveTVPlaysFirstOrdering.order([hd, same], setting: plays, enabledProviders: both, lastPlayedProviderID: "b").first?.providerID, "a")
    }

    // MARK: State

    private final class Store: LiveTVLineupStoring, @unchecked Sendable {
        struct Failure: Error {}
        var preferences: LiveTVLineupPreferences?
        var lineup: LiveTVLineup?
        var failsLineup = false
        var failsPreferences = false
        func load() throws -> (lineup: LiveTVLineup, inventory: LiveTVLineupInventory)? { lineup.map { ($0, .empty) } }
        func save(lineup: LiveTVLineup) throws {
            if failsLineup { throw Failure() }
            self.lineup = lineup
        }
        func save(inventory: LiveTVLineupInventory) throws {}
        func loadPreferences() throws -> LiveTVLineupPreferences? { preferences }
        func save(preferences: LiveTVLineupPreferences) throws {
            if failsPreferences { throw Failure() }
            self.preferences = preferences
        }
    }

    private final class ActionLog {
        var logoOrders: [LiveTVLogoSourceOrder] = []
        var syncNowCount = 0
        var actions: LiveTVLineupState.ApplyActions {
            .init(applyLogoSourceOrder: { self.logoOrders.append($0) }, syncNow: { self.syncNowCount += 1 })
        }
    }

    private func twoProviders(_ state: LiveTVLineupState) {
        state.setProviders([.init(id: "a", name: "A", isEnabled: true), .init(id: "b", name: "B", isEnabled: true)])
    }

    // MARK: Apply dirty state

    func testApplyLightsOnlyWhenTheDraftDiffersFromWhatIsSaved() {
        let state = LiveTVLineupState(store: nil)
        twoProviders(state)
        XCTAssertFalse(state.hasChanges)
        state.toggleSource(.logo, id: "tmdb")
        XCTAssertTrue(state.hasChanges)
        state.toggleSource(.logo, id: "tmdb")
        XCTAssertFalse(state.hasChanges, "a source turned off and on again is not a change")
        state.toggleSource(.guide, id: "extraGuides")
        state.toggleSource(.guide, id: "extraGuides")
        XCTAssertFalse(state.hasChanges)
        state.moveSource(.logo, id: "wikidata", by: -1)
        state.moveSource(.logo, id: "wikidata", by: 1)
        XCTAssertFalse(state.hasChanges, "a source moved and moved back is not a change")
        for _ in 0..<4 { state.advancePlaysFirst() }
        XCTAssertEqual(state.playsFirstChoice, .provider("a"))
        XCTAssertFalse(state.hasChanges, "Plays First cycled back to where it started is not a change")
        state.advancePlaysFirst()
        XCTAssertTrue(state.hasChanges)
    }

    func testApplyingAnUnchangedDraftSavesNothing() {
        let store = Store()
        let state = LiveTVLineupState(store: store, guideSettings: LiveTVGuideSourceSettings(defaults: nil))
        let log = ActionLog()
        state.toggleSource(.logo, id: "tmdb")
        state.toggleSource(.logo, id: "tmdb")
        XCTAssertFalse(state.apply(actions: log.actions))
        XCTAssertNil(store.preferences)
        XCTAssertEqual(state.lastApplyOutcome, LiveTVLineupApplyOutcome())
        XCTAssertTrue(log.logoOrders.isEmpty)
    }

    // MARK: Apply actions

    func testApplyAsksForExactlyOneSyncNowOnlyWhenGuideSourcesChanged() {
        let guide = LiveTVGuideSourceSettings(defaults: nil)
        let state = LiveTVLineupState(store: Store(), guideSettings: guide)
        twoProviders(state)
        let log = ActionLog()
        state.toggleSource(.logo, id: "wikidata")
        state.advancePlaysFirst()
        state.apply(actions: log.actions)
        XCTAssertEqual(log.syncNowCount, 0, "logos and Plays First need no guide rebuild")
        XCTAssertEqual(log.logoOrders.count, 1)
        state.moveSource(.guide, id: "extraGuides", by: -1)
        state.toggleSource(.guide, id: "providerGuides")
        state.apply(actions: log.actions)
        XCTAssertEqual(log.syncNowCount, 1, "one Sync Now for the whole change")
        XCTAssertEqual(log.logoOrders.count, 1)
        XCTAssertEqual(guide.current, LiveTVGuideSourceOrder(order: [.extra, .provider], enabled: [.extra]))
        state.apply(actions: log.actions)
        XCTAssertEqual(log.syncNowCount, 1, "applying again changes nothing")
    }

    // MARK: Atomic apply

    func testAFailedLineupSaveRollsTheSavedPreferencesBackAndChangesNothing() {
        let store = Store()
        let guide = LiveTVGuideSourceSettings(defaults: nil)
        let state = LiveTVLineupState(store: store, guideSettings: guide)
        twoProviders(state)
        let log = ActionLog()
        let before = state.applied
        state.toggleSource(.logo, id: "tmdb")
        state.toggleSource(.guide, id: "extraGuides")
        state.togglePlace("FR")
        store.failsLineup = true
        XCTAssertFalse(state.apply(actions: log.actions))
        XCTAssertTrue(state.storeFailed, "the existing error path")
        XCTAssertEqual(state.applied, before)
        XCTAssertNil(store.lineup)
        XCTAssertTrue(store.preferences?.logoSources.shown(defaultOrder: logoDefault).allSatisfy(\.isOn) ?? true,
                      "the preferences on disk are what they were, not the draft")
        XCTAssertEqual(guide.current, .standard, "the device-wide guide order is untouched")
        XCTAssertEqual(state.lastApplyOutcome, LiveTVLineupApplyOutcome())
        XCTAssertEqual(log.syncNowCount, 0)
        XCTAssertTrue(log.logoOrders.isEmpty)
        XCTAssertTrue(state.sourceEntries(.logo).first?.isOn == false, "the draft is kept for another try")
        XCTAssertTrue(state.hasChanges)
    }

    func testAFailedPreferencesSaveLeavesTheLineupUnsaved() {
        let store = Store()
        let state = LiveTVLineupState(store: store, guideSettings: LiveTVGuideSourceSettings(defaults: nil))
        state.toggleSource(.logo, id: "tmdb")
        state.togglePlace("FR")
        store.failsPreferences = true
        XCTAssertFalse(state.apply())
        XCTAssertTrue(state.storeFailed)
        XCTAssertNil(store.lineup, "no lineup on disk while the preferences are not")
        XCTAssertNil(store.preferences)
    }

    // MARK: Kids

    func testAKidsProfileCannotChangeLogoOrGuideSourcesOrTheDeviceWideGuideOrder() {
        let guide = LiveTVGuideSourceSettings(defaults: nil)
        let state = LiveTVLineupState(store: nil, guideSettings: guide, isKidsProfile: true)
        state.toggleSource(.guide, id: "extraGuides")
        XCTAssertFalse(state.moveSource(.guide, id: "extraGuides", by: -1))
        state.toggleSource(.logo, id: "tmdb")
        state.resetSourceOrder(.guide)
        XCTAssertFalse(state.hasChanges)
        XCTAssertFalse(state.apply())
        XCTAssertEqual(guide.current, .standard)
        XCTAssertTrue(state.sourceEntries(.guide).allSatisfy(\.isOn))
    }

    // MARK: Plays First ordering

    private func candidate(_ provider: String, _ stream: String = "1", height: Int? = nil) -> LiveTVPlaysFirstCandidate {
        LiveTVPlaysFirstCandidate(providerID: provider, streamID: stream, measuredHeight: height)
    }

    private func order(
        _ candidates: [LiveTVPlaysFirstCandidate], _ setting: LiveTVPlaysFirst, last: String? = nil, enabled: [String] = ["a", "b"]
    ) -> [String] {
        LiveTVPlaysFirstOrdering.order(candidates, setting: setting, enabledProviders: enabled, lastPlayedProviderID: last)
            .map { "\($0.providerID)\($0.streamID)" }
    }

    func testProviderOrderPutsTheChosenProviderFirstAndDropsDisabledOnes() {
        let both = [candidate("a"), candidate("b"), candidate("c")]
        XCTAssertEqual(order(both, LiveTVPlaysFirst(mode: .providerOrder, providerOrder: ["b", "a"])), ["b1", "a1"], "c is not enabled")
        XCTAssertEqual(order(both, LiveTVPlaysFirst(), enabled: ["a", "b", "c"]), ["a1", "b1", "c1"], "the configured order by default")
        XCTAssertEqual(order([candidate("a")], LiveTVPlaysFirst(mode: .roundRobin)), ["a1"])
    }

    func testRoundRobinTakesTurnsAndWrapsAround() {
        let round = LiveTVPlaysFirst(mode: .roundRobin)
        let both = [candidate("a"), candidate("b")]
        XCTAssertEqual(order(both, round, last: nil), ["a1", "b1"])
        XCTAssertEqual(order(both, round, last: "a"), ["b1", "a1"])
        XCTAssertEqual(order(both, round, last: "b"), ["a1", "b1"], "after the last provider it wraps")
        XCTAssertEqual(order(both, round, last: "zzz"), ["a1", "b1"], "an unknown last provider changes nothing")
        let three = [candidate("a"), candidate("b"), candidate("c")]
        XCTAssertEqual(order(three, round, last: "b", enabled: ["a", "b", "c"]), ["c1", "a1", "b1"])
    }

    func testRoundRobinKeepsAProvidersStreamsTogether() {
        let round = LiveTVPlaysFirst(mode: .roundRobin)
        let candidates = [candidate("a", "1"), candidate("a", "2"), candidate("b", "1")]
        XCTAssertEqual(order(candidates, round, last: "a"), ["b1", "a1", "a2"])
    }

    func testBestQualityWithAnyUnmeasuredStreamTakesTurns() {
        let best = LiveTVPlaysFirst(mode: .bestQuality)
        XCTAssertEqual(order([candidate("a"), candidate("b")], best, last: "a"), ["b1", "a1"], "nothing measured")
        XCTAssertEqual(order([candidate("a", height: 2_160), candidate("b")], best, last: "a"), ["b1", "a1"], "one unmeasured: no ranking")
        XCTAssertEqual(order([candidate("a", height: 2_160), candidate("b", height: 720)], best, last: "a"), ["a1", "b1"], "the sharper one")
    }

    // MARK: Plays First history

    private func historyDefaults() -> UserDefaults {
        let name = "plays-first-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    func testHistoryRemembersTheLastProviderPerChannelGroupAndSurvivesARelaunch() {
        let defaults = historyDefaults()
        let history = LiveTVPlaysFirstHistory(defaults: defaults, namespace: "profile-1")
        XCTAssertNil(history.lastPlayedProvider(group: "cbc"))
        history.record(provider: "a", group: "cbc")
        history.record(provider: "b", group: "ctv")
        history.record(provider: "b", group: "cbc")
        XCTAssertEqual(history.lastPlayedProvider(group: "cbc"), "b", "the latest tune of the group wins")
        XCTAssertEqual(history.lastPlayedProvider(group: "ctv"), "b")
        let relaunched = LiveTVPlaysFirstHistory(defaults: defaults, namespace: "profile-1")
        XCTAssertEqual(relaunched.lastPlayedProvider(group: "cbc"), "b")
    }

    func testHistoryIsPerProfile() {
        let defaults = historyDefaults()
        LiveTVPlaysFirstHistory(defaults: defaults, namespace: "profile-1").record(provider: "a", group: "cbc")
        XCTAssertNil(LiveTVPlaysFirstHistory(defaults: defaults, namespace: "profile-2").lastPlayedProvider(group: "cbc"))
        XCTAssertEqual(LiveTVPlaysFirstHistory(defaults: defaults, namespace: "profile-1").lastPlayedProvider(group: "cbc"), "a")
    }

    func testHistoryKeepsOnlyTheMostRecentGroups() {
        let history = LiveTVPlaysFirstHistory(defaults: historyDefaults(), namespace: nil)
        let capacity = LiveTVPlaysFirstHistory.capacity
        for index in 0..<(capacity + 5) { history.record(provider: "a", group: "g\(index)") }
        XCTAssertNil(history.lastPlayedProvider(group: "g0"), "the oldest are dropped")
        XCTAssertNil(history.lastPlayedProvider(group: "g4"))
        XCTAssertEqual(history.lastPlayedProvider(group: "g5"), "a")
        XCTAssertEqual(history.lastPlayedProvider(group: "g\(capacity + 4)"), "a")
        history.record(provider: "b", group: "g5")
        history.record(provider: "a", group: "fresh")
        XCTAssertEqual(history.lastPlayedProvider(group: "g5"), "b", "a re-recorded group is the newest, not evicted")
    }

    func testAnUnreadableHistoryIsTreatedAsEmpty() {
        let defaults = historyDefaults()
        defaults.set(Data("garbage".utf8), forKey: "com.plozz.liveTV.playsFirstHistory")
        let history = LiveTVPlaysFirstHistory(defaults: defaults, namespace: nil)
        XCTAssertNil(history.lastPlayedProvider(group: "x"))
        history.record(provider: "a", group: "x")
        XCTAssertEqual(history.lastPlayedProvider(group: "x"), "a")
    }

    func testPreferencesWaitForApplyAndBackDiscards() {
        let store = Store()
        let guide = LiveTVGuideSourceSettings(defaults: nil)
        let state = LiveTVLineupState(store: store, guideSettings: guide)
        state.setProviders([.init(id: "a", name: "A", isEnabled: true), .init(id: "b", name: "B", isEnabled: true)])
        XCTAssertTrue(state.showsPlaysFirst)
        state.toggleSource(.logo, id: "tmdb")
        state.toggleSource(.guide, id: "extraGuides")
        XCTAssertTrue(state.hasChanges)
        XCTAssertNil(store.preferences)
        XCTAssertEqual(guide.current, .standard, "nothing is applied before Apply")
        state.discard()
        XCTAssertFalse(state.hasChanges)

        state.moveSource(.logo, id: "guideIcons", by: -2)
        state.toggleSource(.guide, id: "extraGuides")
        state.advancePlaysFirst()
        _ = state.apply()
        XCTAssertEqual(state.lastApplyOutcome, LiveTVLineupApplyOutcome(
            lineupChanged: false, logoSourcesChanged: true, guideSourcesChanged: true, playsFirstChanged: true))
        XCTAssertEqual(store.preferences?.logoSources.shown(defaultOrder: logoDefault).first?.id, "guideIcons")
        XCTAssertEqual(guide.current.enabled, [.provider], "the guide fetch reads the applied setting")
        let reloaded = LiveTVLineupState(store: store, guideSettings: guide)
        XCTAssertEqual(reloaded.sourceEntries(.logo).first?.id, "guideIcons")
        XCTAssertEqual(reloaded.sourceEntries(.guide).last?.isOn, false)
    }

    func testPlaysFirstNeedsTwoEnabledProviders() {
        let state = LiveTVLineupState(store: nil)
        state.setProviders([.init(id: "a", name: "A", isEnabled: true), .init(id: "b", name: "B", isEnabled: false)])
        XCTAssertFalse(state.showsPlaysFirst)
    }

    func testAnUnreadableSavedValueIsReportedAndNotOverwritten() {
        let defaults = UserDefaults(suiteName: "prefs-\(UUID().uuidString)")!
        let store = LiveTVLineupStore(defaults: defaults, namespace: nil)
        defaults.set("garbage", forKey: "com.plozz.liveTV.lineup.preferences")
        XCTAssertThrowsError(try store.loadPreferences())
        XCTAssertThrowsError(try store.save(preferences: LiveTVLineupPreferences()))
        XCTAssertEqual(defaults.string(forKey: "com.plozz.liveTV.lineup.preferences"), "garbage")
    }

    // MARK: Guide order values

    func testGuideOrderStepsSkipSourcesThatAreOff() {
        XCTAssertEqual(LiveTVGuideSourceOrder.standard.steps, [.provider, .extra])
        XCTAssertEqual(LiveTVGuideSourceOrder(order: [.extra, .provider], enabled: [.provider, .extra]).steps, [.extra, .provider])
        XCTAssertEqual(LiveTVGuideSourceOrder(order: [.provider, .extra], enabled: [.extra]).steps, [.extra])
    }
}
