import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Synthetic specification tests defining the exact multi-provider and within-provider
/// deduplication contract: matching, false-merge guards, winner ranking, failover ordering,
/// cross-source EPG sharing, metadata unioning, and on/off setting behavior.
@MainActor
final class LiveTVMultiProviderDeduplicationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeChannel(
        id: String,
        name: String,
        sourceID: String,
        source: LiveTVPrototypeSource = .iptv,
        groups: [String] = ["CA| Sports"],
        guideID: String? = nil,
        guideName: String? = nil,
        country: String? = nil,
        language: String? = nil,
        logoURL: URL? = nil,
        symbol: String = "tv",
        number: Int = 1
    ) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id,
            number: number,
            name: name,
            category: groups.first ?? "Live TV",
            symbol: symbol,
            accent: 0,
            source: source,
            tagline: "",
            logoURL: logoURL,
            guideID: guideID,
            guideName: guideName,
            configuredSourceID: sourceID,
            language: language,
            country: country,
            groups: groups
        )
    }

    private func makeProgram(
        id: String,
        channelID: String,
        title: String,
        offsetHours: Double = 0,
        durationHours: Double = 1
    ) -> LiveTVPrototypeProgram {
        LiveTVPrototypeProgram(
            id: id,
            channelID: channelID,
            title: title,
            subtitle: "",
            start: now.addingTimeInterval(offsetHours * 3_600),
            end: now.addingTimeInterval((offsetHours + durationHours) * 3_600)
        )
    }

    private func makeQualityStore() -> LiveChannelMeasuredQualityStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dedup-quality-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return LiveChannelMeasuredQualityStore(
            fileURL: directory.appendingPathComponent("measured.json"),
            asyncPersistence: false
        )
    }

    /// Every list writes a language its own way; only a different language keeps two feeds apart.
    func testTheSameLanguageWrittenDifferentlyStillCombines() {
        func count(_ left: String?, _ right: String?) -> Int {
            LiveTVChannelDeduplicator.deduplicate(channels: [("a", left), ("b", right)].map { source, language in
                makeChannel(id: source, name: "Aurora News", sourceID: source, groups: ["CA| News"], language: language)
            }).logicalChannels.count
        }
        for language in ["English", "eng", "en-CA", "ENGLISH", "en", "und", "English;French", "Main audio", nil] {
            XCTAssertEqual(count("EN", language), 1, language ?? "none")
            XCTAssertEqual(count(language, nil), 1, language ?? "none")
        }
        for language in ["French", "fre", "fra", "Français", "fr_CA"] {
            XCTAssertEqual(count("FR", language), 1, language)
            XCTAssertEqual(count("English", language), 2, language)
        }
    }

    func testExplicitLanguagesContradictEvenWhenCountriesComeOnlyFromStationIDs() {
        let channels = [
            makeChannel(id: "a", name: "Aurora News", sourceID: "a", groups: [], guideID: "aurora.us", language: "EN"),
            makeChannel(id: "b", name: "Aurora News", sourceID: "b", groups: [], guideID: "aurora.fr", language: "FR")
        ]
        XCTAssertEqual(LiveTVDedupSpec.deduplicate(channels: channels, now: now).logicalChannels.count, 2)
        let sameLanguage = [channels[0], makeChannel(id: "c", name: "Aurora News", sourceID: "c", groups: [],
                                                    guideID: "aurora.fr", language: "EN")]
        XCTAssertEqual(LiveTVDedupSpec.deduplicate(channels: sameLanguage, now: now).logicalChannels.count, 1)
    }

    func testSpellingToleranceCountsCharactersAndDoesNotCorrectIdeographs() {
        for names in [["星湖南卫视", "星湖北卫视"],
                      ["星光晨间地方文化湖南卫视", "星光晨间地方文化湖北卫视"]] {
            let channels = names.enumerated().map {
                makeChannel(id: String($0.offset), name: $0.element, sourceID: String($0.offset), groups: [])
            }
            XCTAssertEqual(LiveTVDedupSpec.deduplicate(channels: channels, now: now).logicalChannels.count, 2)
        }
        let typo = [
            makeChannel(id: "a", name: "Aurora Adventure", sourceID: "a", groups: []),
            makeChannel(id: "b", name: "Aurora Adveture", sourceID: "b", groups: [])
        ]
        XCTAssertEqual(LiveTVDedupSpec.deduplicate(channels: typo, now: now).logicalChannels.count, 1)
    }

    func testGuideDonorMustOverlapRequestedWindowIncludingPastAndFuture() throws {
        let model = LiveTVPrototypeModel(now: now, channels: [
            makeChannel(id: "a", name: "Aurora News", sourceID: "a"),
            makeChannel(id: "b", name: "Aurora News", sourceID: "b")])
        model.providerPriority = ["a", "b"]
        try model.replacePrograms([
            makeProgram(id: "evening", channelID: "a", title: "Evening", offsetHours: 6),
            makeProgram(id: "current", channelID: "b", title: "Midday", offsetHours: -0.5),
            makeProgram(id: "past", channelID: "b", title: "Earlier", offsetHours: -4),
            makeProgram(id: "future", channelID: "b", title: "Tomorrow", offsetHours: 24)])
        XCTAssertEqual(model.programs(for: "a", from: now, hours: 1).map(\.id), ["current"])
        XCTAssertEqual(model.programs(for: "a", from: now.addingTimeInterval(-4 * 3_600), hours: 1).map(\.id), ["past"])
        XCTAssertEqual(model.programs(for: "a", from: now.addingTimeInterval(24 * 3_600), hours: 1).map(\.id), ["future"])
        XCTAssertEqual(model.programs(for: "a", from: now.addingTimeInterval(6 * 3_600), hours: 1).map(\.id), ["evening"])
    }

    func testDiscontinuedPrimaryDoesNotHideWorkingBackingAndHealthNeverOverridesUserHiddenState() throws {
        let rows = [makeChannel(id: "a", name: "Aurora News", sourceID: "a"),
                    makeChannel(id: "b", name: "Aurora News", sourceID: "b")]
        let model = LiveTVPrototypeModel(now: now, channels: rows)
        model.providerPriority = ["a", "b"]
        try model.replacePrograms([makeProgram(id: "closed", channelID: "a", title: "Channel closed"),
                                   makeProgram(id: "open", channelID: "b", title: "Morning bulletin")])
        XCTAssertEqual(model.visibleChannels.map(\.id), ["a"])
        XCTAssertEqual(model.playbackChannels(for: "a").map(\.id), ["b"])
        XCTAssertEqual(model.programs(for: "a", from: now).map(\.id), ["open"])
        model.setIndexedDiscontinuedChannelIDs(["a", "b"])
        // Loaded real listings supersede stale indexed notices.
        XCTAssertEqual(model.visibleChannels.map(\.id), ["a"])
        try model.replacePrograms([])
        XCTAssertTrue(model.visibleChannels.isEmpty)
        model.setIndexedDiscontinuedChannelIDs([])
        model.setScanHiddenChannelIDs(["a"])
        XCTAssertEqual(model.visibleChannels.map(\.id), ["a"])
        XCTAssertEqual(model.playbackChannels(for: "a").map(\.id), ["b"])
        model.setScanHiddenChannelIDs(["a", "b"])
        XCTAssertTrue(model.visibleChannels.isEmpty)
        model.setScanHiddenChannelIDs([])
        model.hideChannel(try XCTUnwrap(model.channel(id: "a")))
        XCTAssertTrue(model.visibleChannels.isEmpty)
    }

    func testSourceFilterMatchesBackingMembershipInGuideSearchAndAccountPage() async throws {
        let rows = [makeChannel(id: "a", name: "Aurora News", sourceID: "a"),
                    makeChannel(id: "b", name: "Aurora News", sourceID: "b")]
        let model = LiveTVPrototypeModel(now: now, channels: rows)
        model.providerPriority = ["a", "b"]
        model.configuredSourceID = "b"
        XCTAssertEqual(model.visibleChannels.map(\.id), ["a"])
        XCTAssertEqual(model.programmeSearchChannelIDs, ["a"])
        XCTAssertEqual(model.playbackChannels(for: "a").map(\.id), ["b", "a"])
        let accountIDs = try await model.channelIDs(sourceID: "b", list: .all, query: "")
        XCTAssertEqual(accountIDs, ["a"])
    }

    func testFavoriteOrderAndRecentsFollowNewShownSourceWithoutRewritingIDs() throws {
        let rows = [makeChannel(id: "a", name: "Aurora News", sourceID: "a"),
                    makeChannel(id: "b", name: "Aurora News", sourceID: "b"),
                    makeChannel(id: "c", name: "Boreal Weather", sourceID: "a", number: 2)]
        let model = LiveTVPrototypeModel(now: now, channels: rows)
        model.providerPriority = ["a", "b"]
        model.toggleFavorite("a")
        model.toggleFavorite("c")
        model.tune("a")
        XCTAssertTrue(model.recordWatched("a"))
        let order = model.favoriteOrder
        let recent = model.recentChannelIDs
        model.providerPriority = ["b", "a"]
        XCTAssertEqual(model.favoriteOrder, order)
        XCTAssertEqual(model.recentChannelIDs, recent)
        XCTAssertEqual(model.guideChannels.filter { $0.section == .favorites }.map { $0.channel.id }, ["b", "c"])
        XCTAssertEqual(model.guideChannels.filter { $0.section == .recent }.map { $0.channel.id }, ["b"])
        model.tune("b")
        XCTAssertTrue(model.recordWatched("b"))
        XCTAssertEqual(model.guideChannels.filter { $0.section == .recent }.map { $0.channel.id }, ["b"])
    }

    func testMultipleBackingFavoritesAndRecentsOnlyAppearOnce() {
        let model = LiveTVPrototypeModel(now: now, channels: [
            makeChannel(id: "a", name: "Aurora News", sourceID: "a"),
            makeChannel(id: "b", name: "Aurora News", sourceID: "b")])
        model.deduplicateChannels = false
        model.toggleFavorite("a")
        model.toggleFavorite("b")
        model.tune("a")
        XCTAssertTrue(model.recordWatched("a"))
        model.tune("b")
        XCTAssertTrue(model.recordWatched("b"))
        model.providerPriority = ["b", "a"]
        model.deduplicateChannels = true
        XCTAssertEqual(model.favoriteOrder, ["a", "b"])
        XCTAssertEqual(model.recentChannelIDs, ["b", "a"])
        XCTAssertEqual(model.guideChannels.filter { $0.section == .favorites }.map { $0.channel.id }, ["b"])
        XCTAssertEqual(model.guideChannels.filter { $0.section == .recent }.map { $0.channel.id }, ["b"])
    }

    func testGroupOnlyLoopHintsNeverReplaceRealListingsButExplicitNameDoes() throws {
        for group in ["24/7 News", "CINEMA TV SHOWS", "NETFLIX ON AIR", "LUXPLAY"] {
            let model = LiveTVPrototypeModel(now: now, channels: [
                makeChannel(id: "implicit", name: "Aurora News", sourceID: "a", groups: [group]),
                makeChannel(id: "explicit", name: "24/7: Boreal Stories", sourceID: "a", groups: [group])])
            try model.replacePrograms([
                makeProgram(id: "real", channelID: "implicit", title: "News bulletin"),
                makeProgram(id: "ignored", channelID: "explicit", title: "Provider listing")])
            XCTAssertEqual(model.programs(for: "implicit", from: now).map(\.id), ["real"], group)
            XCTAssertEqual(model.programs(for: "explicit", from: now).map(\.isContinuousLoop), [true], group)
        }
    }

    // MARK: - Settings Contract (Default ON / Toggle OFF)

    func testDeduplicateDefaultsToEnabledAndToggleOffRestoresEveryBackingRow() {
        let settings = LiveTVDedupSpec.Settings()
        XCTAssertTrue(settings.deduplicateChannels, "De-duplicate must be ON by default.")
        XCTAssertTrue(settings.collapseWithinProvider, "Within-provider quality variants collapse by default.")

        let channels = [
            makeChannel(id: "west-1", name: "CA EN: TSN 1 4K", sourceID: "westtv"),
            makeChannel(id: "west-2", name: "CA EN: TSN 1 HD", sourceID: "westtv"),
            makeChannel(id: "north-1", name: "TSN 1 (1080p)", sourceID: "northtv", country: "CA")
        ]

        let onResult = LiveTVDedupSpec.deduplicate(channels: channels, settings: settings, now: now)
        XCTAssertEqual(onResult.logicalChannels.count, 1)
        XCTAssertEqual(onResult.logicalChannels[0].backingChannels.count, 3)

        let offResult = LiveTVDedupSpec.deduplicate(
            channels: channels,
            settings: .init(deduplicateChannels: false),
            now: now
        )
        XCTAssertEqual(offResult.logicalChannels.count, 3, "Turning De-duplicate OFF must expose every backing channel row.")
        XCTAssertEqual(offResult.logicalChannels.map(\.primary.id), ["west-1", "west-2", "north-1"])
        XCTAssertTrue(offResult.logicalChannels.allSatisfy { !$0.isCollapsed })

        // Toggling back ON must deterministically recreate the exact same merged logical channel.
        let reEnabled = LiveTVDedupSpec.deduplicate(channels: channels, settings: settings, now: now)
        XCTAssertEqual(reEnabled.logicalChannels, onResult.logicalChannels)
    }

    // MARK: - Positive Merges (Cross-Provider & Within-Provider)

    func testCrossProviderMergesNorthTVWestTVAndPlexIntoOneLogicalChannel() {
        let channels = [
            makeChannel(id: "west-tsn1", name: "CA EN: TSN 1 ᴿᴬᵂ ⁶⁰ᶠᵖˢ", sourceID: "westtv", groups: ["CA| SPORTS RAW"]),
            makeChannel(id: "north-tsn1", name: "CA: TSN 1 (1080p)", sourceID: "northtv", groups: ["CA| Sports"]),
            makeChannel(id: "plex-tsn1", name: "TSN 1", sourceID: "plex", source: .plex, groups: ["CA| Live TV"], country: "CA")
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 1)
        let merged = result.logicalChannels[0]
        XCTAssertTrue(merged.isMultiProvider)
        XCTAssertEqual(merged.backingChannels.count, 3)
        XCTAssertEqual(Set(merged.sourceIDs), ["westtv", "northtv", "plex"])
    }

    func testPackagePrefixChannelMatchesStandardCountryPrefixedChannel() {
        let channels = [
            makeChannel(id: "west-prime", name: "PRIME: GLOBAL MARITIMES ᴿᴬᵂ", sourceID: "westtv", groups: ["CA| PRIME ᴿᴬᵂ ⁶⁰ᶠᵖˢ"]),
            makeChannel(id: "north-hd", name: "CA EN: GLOBAL MARITIMES HD", sourceID: "northtv", groups: ["CA| NEWS EN"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 1)
        XCTAssertEqual(result.logicalChannels[0].backingChannels.count, 2)
    }

    func testSharedXMLTVStationIDMergesAcrossAlternateDisplayNames() {
        let channels = [
            makeChannel(id: "west-bbc1", name: "UK: BBC 1 FHD", sourceID: "westtv", groups: ["UK| ENTERTAINMENT"], guideID: "BBCOne.uk"),
            makeChannel(id: "north-bbc1", name: "BBC One HD", sourceID: "northtv", groups: ["UK| General"], guideID: "BBCOne.uk@HD"),
            makeChannel(id: "west-ctvnc", name: "CA: CTV NewsNet HD", sourceID: "westtv", groups: ["CA| NEWS"], guideID: "CTVNC.ca"),
            makeChannel(id: "north-ctvnc", name: "CA: CTV News Channel", sourceID: "northtv", groups: ["CA| News"], guideID: "CTVNC.ca@SD")
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 2)
        XCTAssertTrue(result.logicalChannels.allSatisfy { $0.backingChannels.count == 2 && $0.matchReason == .sharedStationID })
    }

    func testWithinProviderQualityAndBackupVariantsCollapseAndUnionCategories() {
        let channels = [
            makeChannel(id: "west-sd", name: "CA: SPORTSNET ONE SD", sourceID: "westtv", groups: ["CA| SPORTS"]),
            makeChannel(id: "west-bk", name: "CA: SPORTSNET ONE HD BK", sourceID: "westtv", groups: ["CA| BACKUP"]),
            makeChannel(id: "west-hd", name: "CA: SPORTSNET ONE HD", sourceID: "westtv", groups: ["CA| SPORTS"]),
            makeChannel(id: "west-fhd", name: "CA: SPORTSNET ONE FHD", sourceID: "westtv", groups: ["CA| SPORTS"]),
            makeChannel(id: "west-4k", name: "CA: SPORTSNET ONE 4K HDR 60FPS", sourceID: "westtv", groups: ["CA| 4K UHD"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 1)
        let merged = result.logicalChannels[0]
        XCTAssertEqual(merged.primary.id, "west-4k")
        XCTAssertEqual(merged.backingChannels.map(\.id), ["west-4k", "west-fhd", "west-hd", "west-bk", "west-sd"])
        XCTAssertEqual(Set(merged.mergedCategories), ["CA| 4K UHD", "CA| SPORTS", "CA| BACKUP"])
    }

    func testPunctuationDiacriticsAndAmpersandVariantsMergeCleanly() {
        let channels = [
            makeChannel(id: "west-ae", name: "US: A&E FHD", sourceID: "westtv", groups: ["US| ENTERTAINMENT"]),
            makeChannel(id: "north-ae", name: "US: A and E HD", sourceID: "northtv", groups: ["US| Entertainment"]),
            makeChannel(id: "west-tq", name: "CA FR: Télé-Québec HD", sourceID: "westtv", groups: ["CA| FR QUEBEC"]),
            makeChannel(id: "north-tq", name: "CA FR: TELE QUEBEC FHD", sourceID: "northtv", groups: ["CA| French"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 2)
        XCTAssertTrue(result.logicalChannels.allSatisfy { $0.backingChannels.count == 2 })
    }

    // MARK: - Negative Cases (Must Never False-Merge)

    func testNumberedSisterChannelsNeverCollapse() {
        let channels = [
            makeChannel(id: "1", name: "CA: TSN 1 HD", sourceID: "westtv"),
            makeChannel(id: "2", name: "CA: TSN 2 HD", sourceID: "westtv"),
            makeChannel(id: "3", name: "CA: TSN 3 HD", sourceID: "northtv"),
            makeChannel(id: "4", name: "CA: TSN 4 HD", sourceID: "northtv"),
            makeChannel(id: "5", name: "CA: TSN 5 HD", sourceID: "westtv"),
            makeChannel(id: "6", name: "US: ESPN HD", sourceID: "westtv", groups: ["US| Sports"]),
            makeChannel(id: "7", name: "US: ESPN 2 HD", sourceID: "northtv", groups: ["US| Sports"]),
            makeChannel(id: "8", name: "US: ESPNU HD", sourceID: "northtv", groups: ["US| Sports"]),
            makeChannel(id: "9", name: "UK: BBC One HD", sourceID: "westtv", groups: ["UK| General"]),
            makeChannel(id: "10", name: "UK: BBC Two HD", sourceID: "northtv", groups: ["UK| General"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 10, "Numbered sister channels must stay distinct.")
    }

    func testTimeShiftedAndRegionalFeedsNeverCollapse() {
        let channels = [
            makeChannel(id: "hbo-e", name: "US: HBO East HD", sourceID: "westtv", groups: ["US| Movies"]),
            makeChannel(id: "hbo-w", name: "US: HBO West HD", sourceID: "northtv", groups: ["US| Movies"]),
            makeChannel(id: "cnn-us", name: "US: CNN HD", sourceID: "westtv", groups: ["US| News"]),
            makeChannel(id: "cnn-intl", name: "US: CNN International HD", sourceID: "northtv", groups: ["US| News"]),
            makeChannel(id: "bbc1", name: "UK: BBC One HD", sourceID: "westtv", groups: ["UK| General"]),
            makeChannel(id: "bbc1-p1", name: "UK: BBC One +1 HD", sourceID: "northtv", groups: ["UK| General"]),
            makeChannel(id: "ch4", name: "UK: Channel 4 HD", sourceID: "westtv", groups: ["UK| General"]),
            makeChannel(id: "ch4-p1", name: "UK: Channel 4 +1 HD", sourceID: "northtv", groups: ["UK| General"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 8, "East/West, +1, and International feeds must remain separate.")
    }

    func testLocalAffiliatesCitiesAndCallSignsNeverCollapse() {
        let channels = [
            makeChannel(id: "cbc-tor", name: "CA: CBC Toronto (CBLT) HD", sourceID: "westtv", groups: ["CA| Local"]),
            makeChannel(id: "cbc-van", name: "CA: CBC Vancouver (CBUT) HD", sourceID: "northtv", groups: ["CA| Local"]),
            makeChannel(id: "cbc-hfx", name: "CA: CBC Halifax (CBHT) HD", sourceID: "northtv", groups: ["CA| Local"]),
            makeChannel(id: "cbs-ny", name: "US: CBS 2 (WCBS) New York HD", sourceID: "westtv", groups: ["US| Local"]),
            makeChannel(id: "cbs-la", name: "US: CBS 2 (KCBS) Los Angeles HD", sourceID: "northtv", groups: ["US| Local"]),
            makeChannel(id: "glob-bc", name: "CA: Global BC HD", sourceID: "westtv", groups: ["CA| Local"]),
            makeChannel(id: "glob-mar", name: "CA: Global Maritimes HD", sourceID: "northtv", groups: ["CA| Local"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 7, "Distinct local affiliates, cities, and call signs must never collapse.")
    }

    func testDifferentCountriesWithSameNetworkBrandNeverCollapse() {
        let channels = [
            makeChannel(id: "us-hgtv", name: "US: HGTV HD", sourceID: "westtv", groups: ["US| Lifestyle"]),
            makeChannel(id: "ca-hgtv", name: "CA: HGTV HD", sourceID: "northtv", groups: ["CA| Lifestyle"]),
            makeChannel(id: "uk-hgtv", name: "UK: HGTV HD", sourceID: "northtv", groups: ["UK| Lifestyle"]),
            makeChannel(id: "us-disc", name: "US: Discovery Channel FHD", sourceID: "westtv", groups: ["US| Documentary"]),
            makeChannel(id: "ca-disc", name: "CA: Discovery Channel FHD", sourceID: "northtv", groups: ["CA| Documentary"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 5, "Country boundaries must be strictly preserved even for identical brand names.")
    }

    func testDifferentLanguagesInSameCountryNeverCollapse() {
        let channels = [
            makeChannel(id: "ca-en", name: "CA EN: Discovery HD", sourceID: "westtv", groups: ["CA| Documentary"]),
            makeChannel(id: "ca-bare", name: "CA: Discovery FHD", sourceID: "northtv", groups: ["CA| Documentary"]),
            makeChannel(id: "ca-fr", name: "CA FR: Discovery HD", sourceID: "northtv", groups: ["CA| FR Documentary"]),
            makeChannel(id: "ch-de", name: "CH DE: Eurosport 1 HD", sourceID: "westtv", groups: ["CH| Sports"]),
            makeChannel(id: "ch-fr", name: "CH FR: Eurosport 1 HD", sourceID: "northtv", groups: ["CH| Sports"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        // CA EN + bare CA merge (default EN); CA FR stays separate; CH DE and CH FR stay separate -> 4 logical channels.
        XCTAssertEqual(result.logicalChannels.count, 4, "Distinct audio/broadcast languages must never merge, while default-language bare rows merge with explicit EN.")
        let caEnglish = result.logicalChannels.first { $0.allChannelIDs.contains("ca-en") }
        XCTAssertEqual(caEnglish?.allChannelIDs, ["ca-en", "ca-bare"])
        let caFrench = result.logicalChannels.first { $0.allChannelIDs.contains("ca-fr") }
        XCTAssertEqual(caFrench?.allChannelIDs, ["ca-fr"])
        XCTAssertNotEqual(caEnglish?.id, caFrench?.id)
    }

    func testLiveEventsRadioLibraryChannelsAndShowLoopsRespectKindBoundaries() {
        let channels = [
            makeChannel(id: "ev-1", name: "US: NBA 01: Lakers vs Celtics 19:00", sourceID: "westtv", groups: ["US| NBA PPV"]),
            makeChannel(id: "ev-2", name: "US: NBA 01: Lakers vs Celtics 19:00", sourceID: "northtv", groups: ["US| NBA PPV"]),
            makeChannel(id: "radio-1", name: "UK: BBC Radio 1", sourceID: "westtv", groups: ["UK| Radio"], symbol: "radio"),
            makeChannel(id: "radio-2", name: "UK: BBC Radio 1", sourceID: "northtv", groups: ["UK| Radio"], symbol: "radio"),
            makeChannel(id: "plozz-1", name: "CA: TSN 1", sourceID: "library-1", source: .plozz, groups: ["CA| Sports"], country: "CA"),
            makeChannel(id: "iptv-1", name: "CA: TSN 1 HD", sourceID: "westtv", groups: ["CA| Sports"]),
            makeChannel(id: "loop-1", name: "US: 24/7 THE OFFICE HD", sourceID: "westtv", groups: ["US| 24/7 COMEDY"]),
            makeChannel(id: "loop-2", name: "US: 24/7 THE OFFICE FHD", sourceID: "northtv", groups: ["US| 24/7 Shows"]),
            makeChannel(id: "loop-3", name: "US: 24/7 FRIENDS HD", sourceID: "northtv", groups: ["US| 24/7 Shows"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        // Events stay separate (2), radio stays separate (2), Plozz library channel stays separate from IPTV TSN 1 (2),
        // The Office 24/7 merges across providers (1), Friends 24/7 stays separate (1) => 8 logical channels total.
        XCTAssertEqual(result.logicalChannels.count, 8)
        let officeCluster = result.logicalChannels.first { $0.allChannelIDs.contains("loop-1") }
        XCTAssertEqual(officeCluster?.allChannelIDs, ["loop-1", "loop-2"])
        XCTAssertEqual(officeCluster?.matchReason, .showLoopTitle)
    }

    func testConflictingStrongStationIDsTriggerSplitGuard() {
        // Two feeds whose names look identical after stripping, but carry verified conflicting station IDs.
        let channels = [
            makeChannel(id: "c1", name: "CA: CBC HD", sourceID: "westtv", groups: ["CA| Local"], guideID: "CBLT.ca"),
            makeChannel(id: "c2", name: "CA: CBC FHD", sourceID: "northtv", groups: ["CA| Local"], guideID: "CBUT.ca")
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 2, "Split-guard must keep channels apart when strong XMLTV station IDs contradict.")
    }

    func testAmbiguousUnplacedGenericChannelsDoNotBlindlyMerge() {
        let channels = [
            makeChannel(id: "p1", name: "News", sourceID: "westtv", groups: ["General"]),
            makeChannel(id: "p2", name: "News HD", sourceID: "northtv", groups: ["General"])
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 2, "Unplaced generic names without country or station evidence must not collapse.")
    }

    /// Merged IDs per logical channel, for compact expectations.
    private func clusters(_ channels: [LiveTVPrototypeChannel]) -> Set<Set<String>> {
        Set(LiveTVDedupSpec.deduplicate(channels: channels, now: now).logicalChannels.map { Set($0.allChannelIDs) })
    }

    func testWordsThatLookLikeCallSignsNeverMergeChannels() {
        XCTAssertEqual(clusters([
            makeChannel(id: "w1", name: "WNBA 1", sourceID: "a", groups: ["US| Sports"]),
            makeChannel(id: "w2", name: "WNBA 2", sourceID: "b", groups: ["US| Sports"]),
            makeChannel(id: "w3", name: "WNBA on ION 1", sourceID: "b", groups: ["US| Sports"])
        ]), [["w1"], ["w2"], ["w3"]])
        XCTAssertEqual(clusters([
            makeChannel(id: "d1", name: "WELT", sourceID: "a", groups: ["DE| News"]),
            makeChannel(id: "d2", name: "Welt der Wunder", sourceID: "b", groups: ["DE| Doku"])
        ]), [["d1"], ["d2"]])
    }

    /// Rows of two lists, each list with its own guide IDs. Returns the names that share a row, by list order.
    private func grouped(_ west: [(String, String?)], _ north: [(String, String?)], group: String = "US| GENERAL") -> Set<Set<String>> {
        let rows = [("westtv", west), ("northtv", north)].flatMap { source, rows in
            rows.map { makeChannel(id: "\(source.first!):\($0.0)", name: $0.0, sourceID: source, groups: [group], guideID: $0.1) }
        }
        return clusters(rows)
    }

    func testGeographyInAGuideIDIsNotAFeed() {
        XCTAssertEqual(grouped(
            [("US: CBS 31 (WMBD) PEORIA HD", nil)],
            [("US| CBS 31 PEORIA IL (WMBD)", "loc.CBS (WMBD) Central Illinois, IL")]
        ), [["w:US: CBS 31 (WMBD) PEORIA HD", "n:US| CBS 31 PEORIA IL (WMBD)"]])
        // A West feed whose name omits it is still told apart by its guide ID.
        XCTAssertEqual(grouped([("US: HBO SIGNATURE", "HBOSignature.us")], [("US| HBO SIGNATURE", "HBOSignatureWest.us")]).count, 2)
    }

    func testQualityWordsWithATrailingPlusAreNotPartOfTheName() {
        XCTAssertEqual(grouped([("US: ALPINE SPORTS UHD/4K+", nil), ("US: RIDGE ULTIMATE ³⁸⁴⁰ᴾ+", nil)],
                               [("US| ALPINE SPORTS HD", nil), ("US| RIDGE ULTIMATE 4K+", nil)]).count, 2)
        XCTAssertEqual(grouped([("US: ALPINE SPORTS+ 4K", nil)], [("US| ALPINE SPORTS 4K", nil)]).count, 2, "`+` on the name is a different channel")
    }

    func testUnlabelledFeedBesideItsWestFeedIsTheEastFeed() {
        let west = [("US: ALPINE KIDS HD", nil as String?), ("US: ALPINE KIDS WEST HD", nil)]
        XCTAssertEqual(grouped(west, [("US| ALPINE KIDS EAST HD", nil), ("US| ALPINE KIDS WEST HD", nil)]), [
            ["w:US: ALPINE KIDS HD", "n:US| ALPINE KIDS EAST HD"], ["w:US: ALPINE KIDS WEST HD", "n:US| ALPINE KIDS WEST HD"]
        ])
        // Without a West feed in that list, the unlabelled row could be either.
        XCTAssertEqual(grouped([west[0]], [("US| ALPINE KIDS EAST HD", nil), ("US| ALPINE KIDS WEST HD", nil)]).count, 3)
        // A list that carries both an unlabelled and an East row means two channels.
        XCTAssertEqual(grouped(west, [("US| ALPINE KIDS EAST HD", nil), ("US| ALPINE KIDS HD", nil)]).count, 3)
    }

    func testNestedFillerWordsDoNotConflict() {
        XCTAssertEqual(grouped([("UK: ALPINE! TV +1", nil)], [("UK| ALPINE TV CHANNEL +1", nil)], group: "UK| GENERAL").count, 1)
        XCTAssertEqual(grouped([("US: ALPINE NETWORK", nil)], [("US| ALPINE CHANNEL", nil)]).count, 2)
        XCTAssertEqual(grouped([("US: ALPINE TV", nil)], [("US| ALPINE CHANNEL", nil)]).count, 2)
    }

    func testSimilarWordsUnderOneMistaggedIDAreNotTreatedAsTypos() {
        XCTAssertEqual(clusters([
            makeChannel(id: "fr", name: "CA: HISTORIA", sourceID: "a", groups: ["CA| General"], guideID: "History.ca"),
            makeChannel(id: "en", name: "CA: HISTORY", sourceID: "b", groups: ["CA| General"], guideID: "History.ca")
        ]), [["fr"], ["en"]])
    }

    func testAffiliateMergesHoweverItsCityAndCallSignAreOrdered() {
        XCTAssertEqual(clusters([
            makeChannel(id: "k1", name: "US: CBS 2 (KDKA) PITTSBURGH HD", sourceID: "a", groups: ["US| CBS"]),
            makeChannel(id: "k2", name: "US| CBS 2 PITTSBURGH PA (KDKA)", sourceID: "b", groups: ["ENGLISH US | CBS"]),
            makeChannel(id: "k3", name: "US: CBS 2 (WCBS) NEW YORK HD", sourceID: "a", groups: ["US| CBS"])
        ]), [["k1", "k2"], ["k3"]])
    }

    func testSpacingAndPunctuationDoNotSplitAChannel() {
        for (left, right) in [
            ("UK: SKYMIX DOCS", "UK| SKY MIX DOCS"), ("UK: DRAMA +1", "UK| DRAMA + 1"), ("UK: ITV GRANADA", "UK| ITV 1 GRANADA"),
            ("US: MIKE & MOLLY LIVE", "US| MIKE MOLLY LIVE"), ("CA: GLOBAL VANCOUVER", "CA| GLOBAL VANCOUVER/BC"),
            ("US: NEWS 12 NEW JERSEY", "US| NEW JERSEY 12 NEWS")
        ] {
            let groups = [String(left.prefix(2)) + "| General"]
            XCTAssertEqual(clusters([
                makeChannel(id: "a", name: left, sourceID: "a", groups: groups),
                makeChannel(id: "b", name: right, sourceID: "b", groups: groups)
            ]), [["a", "b"]], left)
        }
    }

    func testMistaggedGuideIDDoesNotSplitAnIdenticalName() {
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "US: AMC PLUS", sourceID: "a", groups: ["US| Entertainment"], guideID: "AMC.us"),
            makeChannel(id: "b", name: "US| AMC PLUS", sourceID: "b", groups: ["US| Entertainment"], guideID: "AMCPlus.us")
        ]), [["a", "b"]])
        // A bare network name is shared by many stations; there the ID is the only thing telling them apart.
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "US: FOX 29", sourceID: "a", groups: ["US| FOX"], guideID: "WUTV.us"),
            makeChannel(id: "b", name: "US| FOX 29", sourceID: "b", groups: ["US| FOX"], guideID: "WFLX.us")
        ]), [["a"], ["b"]])
    }

    func testShowLoopsMatchAcrossCountrySectionsButNotNationalVersionsOrChannels() {
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "UK: 24/7 GUNSMOKE 4K", sourceID: "a", groups: ["UK| 24/7"]),
            makeChannel(id: "b", name: "24/7 GUNSMOKE", sourceID: "b", groups: ["US | 24/7 SHOWS"])
        ]), [["a", "b"]])
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "UK: 24/7 THE OFFICE", sourceID: "a", groups: ["UK| 24/7"]),
            makeChannel(id: "b", name: "24/7 THE OFFICE", sourceID: "b", groups: ["US | 24/7 SHOWS"])
        ]), [["a"], ["b"]])
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "UK: DAVE", sourceID: "a", groups: ["UK| General"], guideID: "Dave.uk"),
            makeChannel(id: "b", name: "24/7 DAVE", sourceID: "b", groups: ["US | 24/7 COMEDY"])
        ]), [["a"], ["b"]])
    }

    func testAffiliateWithoutCallSignMatchesByNetworkNumberAndCity() {
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "US: FOX 24 HD [FORT SMITH]", sourceID: "a", groups: ["US| FOX"]),
            makeChannel(id: "b", name: "US| FOX 24 FORT SMITH AR (KFTA)", sourceID: "b", groups: ["US| FOX"]),
            makeChannel(id: "c", name: "US| CBS 5 FORT SMITH AR (KFSM)", sourceID: "b", groups: ["US| CBS"])
        ]), [["a", "b"], ["c"]])
    }

    func testStationNamedOnlyByCallSignJoinsItsNumberedRows() {
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "US: ABC (WLS)", sourceID: "a", groups: ["US| ABC"]),
            makeChannel(id: "b", name: "US| ABC 7 CHICAGO IL (WLS)", sourceID: "b", groups: ["US| ABC"]),
            makeChannel(id: "c", name: "US: ABC 7 (WLS) CHICAGO HD", sourceID: "a", groups: ["US| ABC"]),
            makeChannel(id: "d", name: "US: ABC 7 (KABC) LOS ANGELES", sourceID: "a", groups: ["US| ABC"])
        ]), [["a", "b", "c"], ["d"]])
    }

    func testSpellingVariantsOfOneNameMerge() {
        func pair(_ a: String, _ b: String, _ groupA: String = "US| GENERAL", _ groupB: String = "USA | GENERAL") -> Bool {
            clusters([
                makeChannel(id: "a", name: a, sourceID: "a", groups: [groupA]),
                makeChannel(id: "b", name: b, sourceID: "b", groups: [groupB])
            ]).count == 1
        }
        XCTAssertTrue(pair("US: REAL AMERICA'S VOICE HD", "US| REAL AMERICAN VOICE"))
        XCTAssertTrue(pair("US: THE FIRST HD", "US| THE FIRST TV"))
        XCTAssertTrue(pair("UK: 4SEVEN", "UK| CHANNEL 4SEVEN", "UK| GENERAL", "UK | GENERAL"))
        XCTAssertTrue(pair("UK: ITV WESTCOUNTRY WEST", "UK| ITV 1 WEST COUNTRY WEST FHD", "UK| GENERAL", "UK | GENERAL"))
        XCTAssertTrue(pair("CA: HOLLYWOOD SUITE 2000S", "CA| HOLLYWOOD SUITE 00' HD", "CA| MOVIES", "CANADA | MOVIES"))
        XCTAssertTrue(pair("US: 24/7 MARTIN", "US| 24/7 MARTIN 1992-1997"))
        XCTAssertTrue(pair("US: 24/7 MASTERCHEF", "24/7 MASTERCHEF USA"))

        XCTAssertFalse(pair("US: 24/7 MASTERCHEF", "24/7 MASTERCHEF UK"))
        XCTAssertFalse(pair("US: MOVIES", "US| THE MOVIE CHANNEL"))
        XCTAssertFalse(pair("UK: CHANNEL 4", "UK| CHANNEL 5", "UK| GENERAL", "UK | GENERAL"))
        XCTAssertFalse(pair("US: BEIN SPORTS XTRA", "US| BEIN SPORTS XTRA N"))
        XCTAssertFalse(pair("US: BIG SPORTS NETWORK 2", "US| BIG SPORTS NETWORK 3"))
    }

    func testOneListCarryingBothSpellingsKeepsThemApart() {
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "US: BIG CITY LIGHTS", sourceID: "a", groups: ["US| MOVIES"]),
            makeChannel(id: "b", name: "US: BIG CITY FIGHTS", sourceID: "a", groups: ["US| MOVIES"]),
            makeChannel(id: "c", name: "US| BIG CITY FIGHTS", sourceID: "b", groups: ["USA | MOVIES"])
        ]), [["a"], ["b", "c"]])
    }

    func testCallSignOnlyRowJoinsWhenOtherListsWriteCityAndState() {
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "US: FOX 10 (KSAZ) PHOENIX HD", sourceID: "a", groups: ["US| FOX ᴴᴰ/ᴿᴬᵂ ⁶⁰ᶠᵖˢ"], guideID: "KSAZ.us"),
            makeChannel(id: "b", name: "US: FOX (KSAZ)", sourceID: "a", groups: ["US| FOX ᴴᴰ/ᴿᴬᵂ ⁶⁰ᶠᵖˢ"]),
            makeChannel(id: "c", name: "US| FOX 10 PHOENIX AZ (KSAZ)", sourceID: "b", groups: ["ENGLISH US | FOX NET"], guideID: "loc.FOX (KSAZ) Phoenix, AZ"),
            makeChannel(id: "d", name: "PRIME: FOX 10 PHOENIX", sourceID: "a", groups: ["US| PRIME"]),
            makeChannel(id: "e", name: "US: FOX NET [PHOENIX AZ]", sourceID: "a", groups: ["US| FOX"])
        ]), [["a", "b", "c", "d", "e"]])
        // A city spelled like a call sign.
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "US: CBS 10 (KWTX) WACO HD", sourceID: "a", groups: ["US| CBS"]),
            makeChannel(id: "b", name: "US| CBS 10 WACO TX (KWTX)", sourceID: "b", groups: ["US| CBS"])
        ]), [["a", "b"]])
    }

    func testNumberedFixtureSlotsStayApart() {
        XCTAssertEqual(clusters([
            makeChannel(id: "a", name: "NCAAF 17:", sourceID: "a", groups: ["US | NCAAF"]),
            makeChannel(id: "b", name: "NCAAF 17:", sourceID: "b", groups: ["US | NCAAF"])
        ]), [["a"], ["b"]])
    }

    func testStationIDsThatOnlySpellTheNameDifferentlyDoNotSplitAChannel() {
        XCTAssertEqual(clusters([
            makeChannel(id: "t1", name: "UK: TNT SPORTS 4", sourceID: "a", groups: ["UK| Sport"], guideID: "TNTSport4.uk"),
            makeChannel(id: "t2", name: "UK: TNT SPORTS 4 HD", sourceID: "b", groups: ["UK| Sport"], guideID: "tntsports4.uk"),
            makeChannel(id: "h1", name: "US: HBO HD", sourceID: "a", groups: ["US| Movies"], guideID: "HBO.us"),
            makeChannel(id: "h2", name: "US: HBO FHD", sourceID: "b", groups: ["US| Movies"], guideID: "HBOWest.us")
        ]), [["t1", "t2"], ["h1"], ["h2"]])
    }

    func testRowsWithoutACountryMergeOnlyWhenTheNameIsUnambiguous() {
        XCTAssertEqual(clusters([
            makeChannel(id: "p", name: "Unbeaten Sports", sourceID: "plex", groups: ["Sports"]),
            makeChannel(id: "r", name: "Unbeaten Sports", sourceID: "roku", groups: ["Live"]),
            makeChannel(id: "x", name: "US: UNBEATEN SPORTS HD", sourceID: "a", groups: ["US| Sports"])
        ]), [["p", "r", "x"]])
        XCTAssertEqual(clusters([
            makeChannel(id: "n", name: "Comedy Central", sourceID: "plex", groups: ["Comedy"]),
            makeChannel(id: "us", name: "US: COMEDY CENTRAL", sourceID: "a", groups: ["US| Ent"]),
            makeChannel(id: "uk", name: "UK: COMEDY CENTRAL", sourceID: "a", groups: ["UK| Ent"])
        ]), [["n"], ["us"], ["uk"]])
    }

    func testLearnedPackageLabelsLeaveBrandsWhole() {
        let shared = ["Alpha TV", "Bravo One", "Charlie", "Delta Kids", "Echo News", "Foxtrot", "Golfo", "Hotel Life", "India Plus"]
        let packaged = shared.enumerated().map {
            makeChannel(id: "p\($0.offset)", name: "ZORP| \($0.element) HD", sourceID: "a", groups: ["US| ZORP"])
        }
        let plain = shared.enumerated().map {
            makeChannel(id: "n\($0.offset)", name: "US: \($0.element)", sourceID: "b", groups: ["US| Ent"])
        }
        XCTAssertEqual(clusters(packaged + plain), Set(shared.indices.map { ["p\($0)", "n\($0)"] }))
        let brand = ["F1", "Golf", "Racing", "Mix", "Arena", "Action", "Cricket", "Tennis", "Darts"].enumerated().map {
            makeChannel(id: "b\($0.offset)", name: "BRANDO | \($0.element)", sourceID: "a", groups: ["US| Sports"])
        }
        let other = makeChannel(id: "f1", name: "US: F1", sourceID: "b", groups: ["US| Sports"])
        XCTAssertEqual(clusters(brand + [other]).count, brand.count + 1)
    }

    func testPoisonedAndPlaceholderStationIDsNeverOverMergeUnrelatedChannels() {
        let channels = [
            // Placeholder `TS` reused across unrelated UK channels (real WestTV corpus bug).
            makeChannel(id: "ts-bbc3", name: "UK: BBC 3 4K", sourceID: "westtv", groups: ["UK| General"], guideID: "TS"),
            makeChannel(id: "ts-cnn", name: "UK: CNN 4K", sourceID: "westtv", groups: ["UK| News"], guideID: "TS"),
            makeChannel(id: "ts-film4", name: "UK: FILM 4 4K", sourceID: "westtv", groups: ["UK| Movies"], guideID: "TS"),
            makeChannel(id: "north-film4", name: "UK| FILM 4 FHD", sourceID: "northtv", groups: ["UK| Movies"]),
            // Catch-all structured station ID reused across 3+ distinct regional channels in one provider.
            makeChannel(id: "fs-det", name: "US: FOX SPORTS DETROIT HD", sourceID: "westtv", groups: ["US| Sports"], guideID: "FOXSports.us"),
            makeChannel(id: "fs-nor", name: "US: FOX SPORTS NORTH HD", sourceID: "westtv", groups: ["US| Sports"], guideID: "FOXSports.us"),
            makeChannel(id: "fs-sun", name: "US: FOX SPORTS SUN HD", sourceID: "westtv", groups: ["US| Sports"], guideID: "FOXSports.us"),
            makeChannel(id: "north-det", name: "US| FOX SPORTS DETROIT HD", sourceID: "northtv", groups: ["US| Sports"], guideID: "US-Fox Sports Detroit")
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        // BBC 3 (1), CNN (1), FILM 4 merged xq+ph (1), FOX SPORTS DETROIT merged xq+ph (1),
        // FOX SPORTS NORTH (1), FOX SPORTS SUN (1) => 6 logical channels.
        XCTAssertEqual(result.logicalChannels.count, 6)
        let film4 = result.logicalChannels.first { $0.allChannelIDs.contains("ts-film4") }
        XCTAssertEqual(film4?.allChannelIDs, ["ts-film4", "north-film4"])
        let detroit = result.logicalChannels.first { $0.allChannelIDs.contains("fs-det") }
        XCTAssertEqual(detroit?.allChannelIDs, ["fs-det", "north-det"])
    }

    func testMistaggedProviderEPGIDsNeverBridgeIncompatibleChannelNames() {
        let channels = [
            // CBBC mis-tagged BBC1.uk must never merge with BBC 1.
            makeChannel(id: "west-cbbc", name: "UK: CBBC 4K", sourceID: "westtv", groups: ["UK| Kids"], guideID: "BBC1.uk"),
            makeChannel(id: "north-cbbc", name: "UK| CBBC FHD", sourceID: "northtv", groups: ["UK| Kids"]),
            makeChannel(id: "west-bbc1", name: "UK: BBC 1 4K", sourceID: "westtv", groups: ["UK| General"], guideID: "BBC1.uk"),
            // Sky Sports Darts mis-tagged SkySportsF1.uk must stay separate from Sky Sports F1.
            makeChannel(id: "west-darts", name: "UK: SKY SPORTS DARTS HD", sourceID: "westtv", groups: ["UK| Sports"], guideID: "SkySportsF1.uk"),
            makeChannel(id: "north-darts", name: "UK| SKY SPORTS DARTS FHD", sourceID: "northtv", groups: ["UK| Sports"]),
            makeChannel(id: "west-f1", name: "UK: SKY SPORTS F1 4K", sourceID: "westtv", groups: ["UK| Sports"], guideID: "SkySportsF1.uk"),
            // One Sky Sports Main Events row mis-tagged SkySportsNews.uk must not pollute Sky Sports News.
            makeChannel(id: "west-ssme-bad", name: "UK: SKY SPORTS MAIN EVENTS HEVC HD", sourceID: "westtv", groups: ["UK| Sports"], guideID: "SkySportsNews.uk"),
            makeChannel(id: "west-ssnews", name: "UK: SKY SPORTS NEWS HD", sourceID: "westtv", groups: ["UK| Sports"], guideID: "SkySportsNews.uk"),
            // Numbered overflow feed mis-tagged with parent station ID must stay separate.
            makeChannel(id: "west-tc", name: "US: TENNIS CHANNEL", sourceID: "westtv", groups: ["US| Sports"], guideID: "TennisChannel.us"),
            makeChannel(id: "west-tc9", name: "US: TENNIS CHANNEL PLUS 9", sourceID: "westtv", groups: ["US| Sports"], guideID: "TennisChannel.us"),
            // Plus-branded streaming channel must not collapse into linear sibling.
            makeChannel(id: "west-disc", name: "UK: DISCOVERY 4K", sourceID: "westtv", groups: ["UK| Docs"], guideID: "Discovery.uk"),
            makeChannel(id: "west-disc-plus", name: "UK: DISCOVERY+ 4K", sourceID: "westtv", groups: ["UK| Docs"], guideID: "Discovery.uk")
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        // CBBC (xq+ph), BBC 1, Sky Sports Darts (xq+ph), Sky Sports F1, Sky Sports Main Events (bad tag),
        // Sky Sports News, Tennis Channel, Tennis Channel Plus 9, Discovery, Discovery+ => 10 logical channels.
        XCTAssertEqual(result.logicalChannels.count, 10)
        XCTAssertEqual(result.logicalChannels.first { $0.allChannelIDs.contains("west-cbbc") }?.allChannelIDs, ["west-cbbc", "north-cbbc"])
        XCTAssertEqual(result.logicalChannels.first { $0.allChannelIDs.contains("west-darts") }?.allChannelIDs, ["west-darts", "north-darts"])
        XCTAssertEqual(result.logicalChannels.first { $0.allChannelIDs.contains("west-ssnews") }?.allChannelIDs, ["west-ssnews"])
        XCTAssertEqual(result.logicalChannels.first { $0.allChannelIDs.contains("west-tc") }?.allChannelIDs, ["west-tc"])
        XCTAssertEqual(result.logicalChannels.first { $0.allChannelIDs.contains("west-disc") }?.allChannelIDs, ["west-disc"])
    }

    func testBrandWordsAndStationOnlyEastFeedMergeCleanlyWhilePreservingWestFeedSplit() {
        let channels = [
            // "Comedy Central" must not trip the "central" feed qualifier, and NorthTV's verbose
            // Eastern Feed EPG label must merge with bare US Comedy Central while keeping West separate.
            makeChannel(id: "west-cc-raw", name: "AT&T: COMEDY CENTRAL ᴿᴬᵂ", sourceID: "westtv", groups: ["US| AT&T DIRECTV ᴿᴬᵂ"]),
            makeChannel(id: "west-cc-hd", name: "US: COMEDY CENTRAL HD", sourceID: "westtv", groups: ["US| ENTERTAINMENT"], guideID: "ComedyCentral.us"),
            makeChannel(id: "north-cc-hd", name: "US| COMEDY CENTRAL HD", sourceID: "northtv", groups: ["US| Entertainment"], guideID: "US-Comedy Central (US) - Eastern Feed"),
            makeChannel(id: "north-cc-west", name: "US| COMEDY CENTRAL WEST HD", sourceID: "northtv", groups: ["US| Entertainment"], guideID: "ComedyCentral.us"),
            // Bare CA: BBC CANADA merges with NorthTV's CA| BBC CANADA tagged "ca.BBC Canada East".
            makeChannel(id: "west-bbcca", name: "CA: BBC CANADA", sourceID: "westtv", groups: ["CA| ENTERTAINMENT"]),
            makeChannel(id: "north-bbcca", name: "CA| BBC CANADA", sourceID: "northtv", groups: ["CA| Entertainment"], guideID: "ca.BBC Canada East"),
            // Non-default station-only qualifier (west/international) still protects against false merge.
            makeChannel(id: "west-tv5", name: "CA| TV5 QUEBEC HD", sourceID: "westtv", groups: ["CA| FR"]),
            makeChannel(id: "north-tv5-west", name: "CA| TV5 QUEBEC HD", sourceID: "northtv", groups: ["CA| FR"], guideID: "ca.tv5-international-west")
        ]

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        // Comedy Central (3 merged), Comedy Central West (1), BBC Canada (2 merged), TV5 Quebec (2 kept apart) => 5 logical channels.
        XCTAssertEqual(result.logicalChannels.count, 5)
        let cc = result.logicalChannels.first { $0.allChannelIDs.contains("west-cc-raw") }
        XCTAssertEqual(cc?.allChannelIDs, ["west-cc-raw", "west-cc-hd", "north-cc-hd"])
        let ccWest = result.logicalChannels.first { $0.allChannelIDs.contains("north-cc-west") }
        XCTAssertEqual(ccWest?.allChannelIDs, ["north-cc-west"])
        let bbcCA = result.logicalChannels.first { $0.allChannelIDs.contains("west-bbcca") }
        XCTAssertEqual(bbcCA?.allChannelIDs, ["west-bbcca", "north-bbcca"])
    }

    // MARK: - Winner Selection, Measured Quality & Failover Ordering

    func testMeasuredResolutionBeatsUnverifiedFake4KClaim() {
        let store = makeQualityStore()
        // WestTV claims "4K" in name, but playback measured 720p (not certified 4K).
        let fake4K = makeChannel(id: "west-fake4k", name: "CA: TSN 1 4K", sourceID: "westtv")
        // NorthTV claims "FHD" in name, and playback measured real 1080p.
        let real1080p = makeChannel(id: "north-1080p", name: "CA: TSN 1 FHD", sourceID: "northtv")

        store.record(height: 720, sourceID: fake4K.qualityKey.sourceID, channelID: fake4K.qualityKey.channelID, at: now)
        store.record(height: 1_080, sourceID: real1080p.qualityKey.sourceID, channelID: real1080p.qualityKey.channelID, at: now)

        let result = LiveTVDedupSpec.deduplicate(
            channels: [fake4K, real1080p],
            measuredQuality: store,
            now: now
        )
        XCTAssertEqual(result.logicalChannels.count, 1)
        XCTAssertEqual(result.logicalChannels[0].primary.id, "north-1080p", "Measured 1080p must beat a fake 4K stream measured at 720p.")
        XCTAssertEqual(result.logicalChannels[0].alternates.map(\.id), ["west-fake4k"])
    }

    func testCertified4KOutranksUnmeasured4KClaim() {
        let store = makeQualityStore()
        let unmeasured4K = makeChannel(id: "west-4k", name: "US: Fox Sports 1 4K", sourceID: "westtv", groups: ["US| Sports"])
        let certified4K = makeChannel(id: "north-4k", name: "US: Fox Sports 1 UHD", sourceID: "northtv", groups: ["US| Sports"])

        store.record(height: 2_160, sourceID: certified4K.qualityKey.sourceID, channelID: certified4K.qualityKey.channelID, at: now)

        let result = LiveTVDedupSpec.deduplicate(
            channels: [unmeasured4K, certified4K],
            settings: .init(providerPriority: ["westtv", "northtv"]),
            measuredQuality: store,
            now: now
        )
        XCTAssertEqual(result.logicalChannels[0].primary.id, "north-4k", "Verified 2160p must outrank an unmeasured 4K label even if the other provider has higher tie-break priority.")
    }

    func testProviderPriorityBreaksQualityTiesAndUnhealthySourceDemotes() {
        let xq = makeChannel(id: "west-espn", name: "US: ESPN FHD", sourceID: "westtv", groups: ["US| Sports"])
        let ph = makeChannel(id: "north-espn", name: "US: ESPN FHD", sourceID: "northtv", groups: ["US| Sports"])

        let preferNorthTV = LiveTVDedupSpec.deduplicate(
            channels: [xq, ph],
            settings: .init(providerPriority: ["northtv", "westtv"]),
            now: now
        )
        XCTAssertEqual(preferNorthTV.logicalChannels[0].primary.id, "north-espn")
        XCTAssertEqual(preferNorthTV.logicalChannels[0].alternates.map(\.id), ["west-espn"])

        let preferWestTV = LiveTVDedupSpec.deduplicate(
            channels: [xq, ph],
            settings: .init(providerPriority: ["westtv", "northtv"]),
            now: now
        )
        XCTAssertEqual(preferWestTV.logicalChannels[0].primary.id, "west-espn")

        // If the preferred provider's stream is unhealthy, failover promotes the healthy alternate.
        let unhealthyFailover = LiveTVDedupSpec.deduplicate(
            channels: [xq, ph],
            settings: .init(providerPriority: ["westtv", "northtv"]),
            unhealthyChannelIDs: ["west-espn"],
            now: now
        )
        XCTAssertEqual(unhealthyFailover.logicalChannels[0].primary.id, "north-espn")
        XCTAssertEqual(unhealthyFailover.logicalChannels[0].alternates.map(\.id), ["west-espn"])
    }

    func testWinnerSelectionIsIndependentOfAsyncProviderArrivalOrder() {
        let a = makeChannel(id: "west-1", name: "CA: TSN 1 4K", sourceID: "westtv")
        let b = makeChannel(id: "north-1", name: "CA: TSN 1 FHD", sourceID: "northtv")
        let c = makeChannel(id: "plex-1", name: "CA: TSN 1 HD", sourceID: "plex", source: .plex)
        let settings = LiveTVDedupSpec.Settings(providerPriority: ["westtv", "northtv", "plex"])

        let order1 = LiveTVDedupSpec.deduplicate(channels: [a, b, c], settings: settings, now: now).logicalChannels
        let order2 = LiveTVDedupSpec.deduplicate(channels: [c, b, a], settings: settings, now: now).logicalChannels
        let order3 = LiveTVDedupSpec.deduplicate(channels: [b, c, a], settings: settings, now: now).logicalChannels

        XCTAssertEqual(order1, order2)
        XCTAssertEqual(order2, order3)
    }

    // MARK: - Cross-Source EPG Sharing & Metadata Union

    func testBestStreamSharesEPGFromMatchedPeerWithoutInterleavingFeeds() {
        let xq4K = makeChannel(
            id: "west-tsn1", name: "CA: TSN 1 4K HDR", sourceID: "westtv",
            groups: ["CA| 4K"], guideID: "TSN1.ca"
        )
        let phHD = makeChannel(
            id: "north-tsn1", name: "CA: TSN 1 HD", sourceID: "northtv",
            groups: ["CA| Sports"], guideID: "TSN1.ca",
            logoURL: URL(string: "https://logos.example.test/tsn1.png")
        )
        let northtvPrograms = [
            makeProgram(id: "north-p1", channelID: "north-tsn1", title: "SportsCentre", offsetHours: -0.5, durationHours: 1),
            makeProgram(id: "north-p2", channelID: "north-tsn1", title: "NHL Tonight", offsetHours: 0.5, durationHours: 1)
        ]

        // WestTV wins playback (4K HDR), NorthTV supplies EPG and logo!
        let uplifted = LiveTVDedupSpec.deduplicate(
            channels: [xq4K, phHD],
            programsByChannelID: ["north-tsn1": northtvPrograms],
            now: now
        )
        XCTAssertEqual(uplifted.logicalChannels.count, 1)
        let merged = uplifted.logicalChannels[0]
        XCTAssertEqual(merged.primary.id, "west-tsn1")
        XCTAssertEqual(merged.guideDonorChannelID, "north-tsn1")
        XCTAssertEqual(merged.programs.map(\.title), ["SportsCentre", "NHL Tonight"])
        XCTAssertEqual(merged.mergedLogoURL, URL(string: "https://logos.example.test/tsn1.png"))
        XCTAssertEqual(uplifted.epgUpliftedCount, 1)

        // When BOTH providers have EPG, pick ONE complete donor — never splice/interleave programmes from both.
        let xqPrograms = [
            makeProgram(id: "west-p1", channelID: "west-tsn1", title: "SportsCentre (XQ)", offsetHours: -0.5, durationHours: 1)
        ]
        let bothHaveEPG = LiveTVDedupSpec.deduplicate(
            channels: [xq4K, phHD],
            settings: .init(providerPriority: ["westtv", "northtv"]),
            programsByChannelID: ["west-tsn1": xqPrograms, "north-tsn1": northtvPrograms],
            now: now
        )
        XCTAssertEqual(bothHaveEPG.logicalChannels[0].guideDonorChannelID, "west-tsn1")
        XCTAssertEqual(
            bothHaveEPG.logicalChannels[0].programs.map(\.id),
            ["west-p1"],
            "Must never interleave airings from two different EPG feeds into one timeline."
        )
    }

    func testRemovingWinningProviderSeamlesslyPromotesAlternateBackingSource() {
        let xq = makeChannel(id: "west-espn", name: "US: ESPN 4K", sourceID: "westtv", groups: ["US| Sports"], guideID: "ESPN.us")
        let ph = makeChannel(id: "north-espn", name: "US: ESPN HD", sourceID: "northtv", groups: ["US| Sports"], guideID: "ESPN.us")

        let both = LiveTVDedupSpec.deduplicate(channels: [xq, ph], now: now).logicalChannels
        let afterRemoval = LiveTVDedupSpec.deduplicate(channels: [ph], now: now).logicalChannels

        XCTAssertEqual(both.count, 1)
        XCTAssertEqual(afterRemoval.count, 1)
        XCTAssertEqual(both[0].id, afterRemoval[0].id, "Logical channel identity must stay stable so favorites/recents survive removing one provider.")
        XCTAssertEqual(afterRemoval[0].primary.id, "north-espn")
    }

    // MARK: - Scale & Performance Sanity

    func testLargeThreeProviderLineupDeduplicatesDeterministically() {
        var channels: [LiveTVPrototypeChannel] = []
        channels.reserveCapacity(6_000)
        // 2,000 shared linear channels across 3 providers (with quality variants) = 6,000 input rows -> 2,000 logical rows.
        for index in 1...2_000 {
            channels.append(makeChannel(
                id: "west-\(index)", name: "CA: Network \(index) 4K", sourceID: "westtv",
                groups: ["CA| General"], guideID: "Network\(index).ca", number: index
            ))
            channels.append(makeChannel(
                id: "north-\(index)", name: "CA: Network \(index) HD", sourceID: "northtv",
                groups: ["CA| General"], guideID: "Network\(index).ca", number: index
            ))
            channels.append(makeChannel(
                id: "west-bk-\(index)", name: "CA: Network \(index) HD BK", sourceID: "westtv",
                groups: ["CA| Backup"], guideID: "Network\(index).ca", number: index + 10_000
            ))
        }

        let result = LiveTVDedupSpec.deduplicate(channels: channels, now: now)
        XCTAssertEqual(result.logicalChannels.count, 2_000)
        XCTAssertTrue(result.logicalChannels.allSatisfy { $0.primary.id.hasPrefix("west-") && !$0.primary.id.hasPrefix("west-bk-") })
        XCTAssertTrue(result.logicalChannels.allSatisfy { $0.backingChannels.count == 3 })
    }
}
