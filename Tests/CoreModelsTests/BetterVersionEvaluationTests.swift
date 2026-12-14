import CoreModels
import Foundation
import XCTest

final class BetterVersionEvaluationTests: XCTestCase {
    private enum Constants {
        static let defaultSearchTimeoutSeconds = 10
        static let defaultPromptCountdownSeconds = 12
        static let defaultMaxOptionsPerSource = 2

        static let minSearchTimeoutSeconds = 3
        static let maxSearchTimeoutSeconds = 30
        static let minPromptCountdownSeconds = 5
        static let maxPromptCountdownSeconds = 30
        static let minOptionsPerSource = 1
        static let maxOptionsPerSource = 3

        static let uhdWidth = 3840
        static let uhdHeight = 2160
        static let fullHDWidth = 1920
        static let fullHDHeight = 1080
        static let hdWidth = 1280
        static let hdHeight = 720

        static let iptvBitrateBps = 4_000_000
        static let belowThresholdBitrateBps = 5_000_000
        static let ratioOnlyBitrateBps = 5_500_000
        static let tvCleanBitrateBps = 10_000_000
        static let tvUHDComparableBitrateBps = 11_000_000
        static let nasBitrateBps = 24_000_000
        static let uhdRemuxBitrateBps = 62_000_000

        static let iptvAccountID = "iptv-live"
        static let nasAccountID = "nas-main"
        static let plexAccountID = "plex-home"
        static let jellyfinAccountID = "jellyfin-home"
        static let radarrManagerID = "radarr-primary"

        static let movieTMDBID = 693_134
        static let seriesTMDBID = 1_399
    }

    private let fullDisplayCapabilities = MediaCapabilities(
        supportsHEVC: true,
        supportsAV1: true,
        supportsHDR10: true,
        supportsHLG: true,
        supportsDolbyVision: true,
        maxOutputChannels: 8,
        supportsAtmos: true,
        supportsDTSPassthrough: true
    )

    // MARK: - Preferences & PlaybackSettings persistence

    func testBetterVersionPreferencesDefaultsTargetsAndBounds() {
        let defaults = BetterVersionPreferences.default

        XCTAssertEqual(defaults.promptMode, .automatic)
        XCTAssertEqual(defaults.searchTimeoutSeconds, Constants.defaultSearchTimeoutSeconds)
        XCTAssertEqual(defaults.promptCountdownSeconds, Constants.defaultPromptCountdownSeconds)
        XCTAssertEqual(defaults.maxOptionsPerSource, Constants.defaultMaxOptionsPerSource)
        XCTAssertTrue(defaults.isAutomaticDiscoveryEnabled)
        XCTAssertTrue(defaults.defersPrePlayCrossSourceDiscovery)

        XCTAssertEqual(defaults.movieTarget.video, .uhd4K)
        XCTAssertEqual(defaults.movieTarget.audio, .bestAvailable)
        XCTAssertTrue(defaults.movieTarget.preferHDR)
        XCTAssertTrue(defaults.movieTarget.excludeDiscImages)

        XCTAssertEqual(defaults.tvTarget.video, .fullHD1080p)
        XCTAssertEqual(defaults.tvTarget.audio, .bestAvailable)
        XCTAssertFalse(defaults.tvTarget.preferHDR)
        XCTAssertTrue(defaults.tvTarget.excludeDiscImages)

        XCTAssertEqual(defaults.target(for: .movie), defaults.movieTarget)
        XCTAssertEqual(defaults.target(for: .episode), defaults.tvTarget)
        XCTAssertEqual(defaults.target(for: .series), defaults.tvTarget)
        XCTAssertEqual(defaults.target(for: .season), defaults.tvTarget)

        let lowClamped = BetterVersionPreferences(
            promptMode: .off,
            searchTimeoutSeconds: 0,
            promptCountdownSeconds: 1,
            maxOptionsPerSource: 0
        )
        XCTAssertEqual(lowClamped.searchTimeoutSeconds, Constants.minSearchTimeoutSeconds)
        XCTAssertEqual(lowClamped.promptCountdownSeconds, Constants.minPromptCountdownSeconds)
        XCTAssertEqual(lowClamped.maxOptionsPerSource, Constants.minOptionsPerSource)
        XCTAssertFalse(lowClamped.isAutomaticDiscoveryEnabled)
        XCTAssertFalse(lowClamped.defersPrePlayCrossSourceDiscovery)

        let highClamped = BetterVersionPreferences(
            promptMode: .manualOnly,
            searchTimeoutSeconds: 120,
            promptCountdownSeconds: 90,
            maxOptionsPerSource: 10
        )
        XCTAssertEqual(highClamped.searchTimeoutSeconds, Constants.maxSearchTimeoutSeconds)
        XCTAssertEqual(highClamped.promptCountdownSeconds, Constants.maxPromptCountdownSeconds)
        XCTAssertEqual(highClamped.maxOptionsPerSource, Constants.maxOptionsPerSource)
        XCTAssertFalse(highClamped.isAutomaticDiscoveryEnabled)
        XCTAssertTrue(highClamped.defersPrePlayCrossSourceDiscovery)
    }

    func testPlaybackSettingsBetterVersionsCodableRoundTripAndLegacyFallback() throws {
        var settings = PlaybackSettings.default
        settings.betterVersions = BetterVersionPreferences(
            promptMode: .manualOnly,
            searchTimeoutSeconds: 15,
            promptCountdownSeconds: 20,
            maxOptionsPerSource: 1,
            movieTarget: BetterVersionQualityTarget(
                video: .uhd4K,
                audio: .dolbyAtmos,
                preferHDR: true,
                excludeDiscImages: true
            ),
            tvTarget: BetterVersionQualityTarget(
                video: .fullHD1080p,
                audio: .bestAvailable,
                preferHDR: false,
                excludeDiscImages: false
            )
        )

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(PlaybackSettings.self, from: encoded)
        XCTAssertEqual(decoded.betterVersions, settings.betterVersions)

        let legacyJSON = Data(#"{"skipIntros":true,"rememberVersionPerSeries":false}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(PlaybackSettings.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.betterVersions, .default)
    }

    // MARK: - Disc image detection & upgrade quality target

    func testDiscImageDetectionForMediaVersionAndMediaItem() {
        let isoContainer = MediaVersion(id: "iso-c", container: "ISO")
        let bdmvContainer = MediaVersion(id: "bdmv-c", container: "bdmv")
        let blurayContainer = MediaVersion(id: "br-c", container: "bluray")
        let dvdContainer = MediaVersion(id: "dvd-c", container: "dvd")
        let isoFile = MediaVersion(id: "iso-f", fileName: "Dune.Part.Two.2024.iso")
        let bdmvFile = MediaVersion(id: "bdmv-f", fileName: "Dune/BDMV/index.bdmv")
        let isoName = MediaVersion(id: "iso-n", name: "Dune.2024.ISO")
        var menuVersion = MediaVersion(id: "menu-v", fileName: "Dune.mkv", container: "mkv")
        menuVersion.discMenuAvailability = .available

        let ordinaryMKV = MediaVersion(id: "mkv", fileName: "Dune.2024.2160p.mkv", container: "mkv")
        let ordinaryMP4 = MediaVersion(id: "mp4", fileName: "Dune.2024.1080p.mp4", container: "mp4")

        XCTAssertTrue(isoContainer.isDiscImage)
        XCTAssertTrue(bdmvContainer.isDiscImage)
        XCTAssertTrue(blurayContainer.isDiscImage)
        XCTAssertTrue(dvdContainer.isDiscImage)
        XCTAssertTrue(isoFile.isDiscImage)
        XCTAssertTrue(bdmvFile.isDiscImage)
        XCTAssertTrue(isoName.isDiscImage)
        XCTAssertTrue(menuVersion.isDiscImage)
        XCTAssertFalse(ordinaryMKV.isDiscImage)
        XCTAssertFalse(ordinaryMP4.isDiscImage)

        let selectedISOItem = MediaItem(
            id: "item-selected-iso",
            title: "Dune",
            kind: .movie,
            versions: [ordinaryMKV, isoFile],
            selectedVersionID: isoFile.id
        )
        XCTAssertTrue(selectedISOItem.isDiscImage)

        let selectedMKVItem = MediaItem(
            id: "item-selected-mkv",
            title: "Dune",
            kind: .movie,
            versions: [ordinaryMKV, isoFile],
            selectedVersionID: ordinaryMKV.id
        )
        XCTAssertFalse(selectedMKVItem.isDiscImage)

        let mediaInfoISOItem = MediaItem(
            id: "item-mediainfo-iso",
            title: "Dune",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(container: "iso", fileName: "Dune.iso")
        )
        XCTAssertTrue(mediaInfoISOItem.isDiscImage)

        let allVersionsISOItem = MediaItem(
            id: "item-all-iso",
            title: "Dune",
            kind: .movie,
            versions: [isoContainer, bdmvFile]
        )
        XCTAssertTrue(allVersionsISOItem.isDiscImage)

        let ordinaryItem = MediaItem(
            id: "item-mkv",
            title: "Dune",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(container: "mkv", fileName: "Dune.mkv"),
            versions: [ordinaryMKV]
        )
        XCTAssertFalse(ordinaryItem.isDiscImage)
    }

    func testMediaUpgradeQualityTargetExcludeDiscImagesRejectsFourKISOAndAcceptsFourKMKV() {
        let fourKISO = MediaVersion(
            id: "4k-iso",
            fileName: "Movie.2160p.iso",
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            container: "iso"
        )
        let fourKMKV = MediaVersion(
            id: "4k-mkv",
            fileName: "Movie.2160p.mkv",
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            container: "mkv"
        )

        let nonISOTarget = MediaUpgradeQualityTarget(
            video: .uhd4K,
            audio: .bestAvailable,
            excludeDiscImages: true
        )
        XCTAssertEqual(nonISOTarget.assess(ofAccessibleCopies: [fourKISO]), .belowTarget)
        XCTAssertEqual(nonISOTarget.assess(ofAccessibleCopies: [fourKMKV]), .meetsTarget)
        XCTAssertEqual(nonISOTarget.assess(ofAccessibleCopies: [fourKISO, fourKMKV]), .meetsTarget)

        let allowingISOTarget = MediaUpgradeQualityTarget(
            video: .uhd4K,
            audio: .bestAvailable,
            excludeDiscImages: false
        )
        XCTAssertEqual(allowingISOTarget.assess(ofAccessibleCopies: [fourKISO]), .meetsTarget)
    }

    // MARK: - Movie vs TV ranking

    func testMovieTargetPromotesFourKDVAtmosAndSeerrWhenPlaying1080pAndSuppressesWhenAlreadyMet() {
        let movieTarget = BetterVersionQualityTarget(
            video: .uhd4K,
            audio: .dolbyAtmos,
            preferHDR: true,
            excludeDiscImages: true
        )
        let playing1080p = PlaybackQualitySnapshot(
            sourceAccountID: Constants.jellyfinAccountID,
            itemID: "movie-1080",
            versionID: "v-1080",
            width: Constants.fullHDWidth,
            height: Constants.fullHDHeight,
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            bitrateBps: Constants.tvCleanBitrateBps
        )
        let plexFourKItem = MediaItem(
            id: "plex-movie-4k",
            title: "Dune: Part Two",
            kind: .movie,
            sourceAccountID: Constants.plexAccountID
        )
        let plexFourKVersion = MediaVersion(
            id: "v-4k-dv-atmos",
            fileName: "Dune.Part.Two.2160p.DV.Atmos.mkv",
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            bitrate: Constants.uhdRemuxBitrateBps,
            videoCodec: "hevc",
            videoRange: "DOVI",
            audioCodec: "truehd",
            audioChannels: 8,
            audioProfile: "Dolby Atmos",
            container: "mkv",
            sourceItemID: plexFourKItem.id,
            sourceAccountID: Constants.plexAccountID
        )
        let seerRequest = BetterVersionRequestInput(
            channel: .seer(
                tmdbID: Constants.movieTMDBID,
                mediaType: "movie",
                serverName: "Seerr",
                availability: .unknown
            ),
            video: .uhd4K,
            audio: .dolbyAtmos,
            replacesExisting: true
        )
        let arrUpgrade = BetterVersionRequestInput(
            channel: .arrUpgrade(
                managerID: Constants.radarrManagerID,
                managerName: "Radarr",
                item: plexFourKItem
            ),
            video: .uhd4K,
            audio: .dolbyAtmos,
            replacesExisting: true
        )

        let upgraded = BetterVersionRanker.evaluate(
            current: playing1080p,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.plexAccountID,
                    accountName: "Plex Home",
                    providerKind: .plex,
                    item: plexFourKItem,
                    version: plexFourKVersion
                )
            ],
            requests: [seerRequest, arrUpgrade],
            target: movieTarget,
            capabilities: fullDisplayCapabilities
        )

        XCTAssertTrue(upgraded.hasBetterOptions)
        XCTAssertTrue(upgraded.candidates.contains {
            if case let .playCopy(accountID, _, _, versionID) = $0.action {
                return accountID == Constants.plexAccountID && versionID == plexFourKVersion.id && $0.meetsTarget
            }
            return false
        })
        XCTAssertTrue(upgraded.candidates.contains {
            if case let .requestSeer(tmdbID, mediaType, video, audio, replacesExisting) = $0.action {
                return tmdbID == Constants.movieTMDBID
                    && mediaType == "movie"
                    && video == .uhd4K
                    && audio == .dolbyAtmos
                    && replacesExisting
            }
            return false
        })
        XCTAssertTrue(upgraded.candidates.contains {
            if case let .triggerArrUpgrade(managerID, _, replacesExisting) = $0.action {
                return managerID == Constants.radarrManagerID && replacesExisting
            }
            return false
        })

        // Already playing 4K DV Atmos MKV: meets target -> no Seerr/Arr request and no false prompt.
        let playingFourKDVAtmos = PlaybackQualitySnapshot(
            sourceAccountID: Constants.plexAccountID,
            itemID: plexFourKItem.id,
            versionID: plexFourKVersion.id,
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            videoRange: "DOVI",
            isHDR: true,
            isDolbyVision: true,
            audioCodec: "truehd",
            audioProfile: "Dolby Atmos",
            audioChannels: 8,
            isAtmos: true,
            bitrateBps: Constants.uhdRemuxBitrateBps
        )
        let alreadyBest = BetterVersionRanker.evaluate(
            current: playingFourKDVAtmos,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.plexAccountID,
                    accountName: "Plex Home",
                    providerKind: .plex,
                    item: plexFourKItem,
                    version: plexFourKVersion
                )
            ],
            requests: [seerRequest, arrUpgrade],
            target: movieTarget,
            capabilities: fullDisplayCapabilities
        )
        XCTAssertFalse(alreadyBest.hasBetterOptions)
        XCTAssertTrue(alreadyBest.candidates.isEmpty)
    }

    func testTVTargetDoesNotPushFourKOverClean1080pAndPromotes1080pOver720p() {
        let tvTarget = BetterVersionQualityTarget.defaultTV
        let playingClean1080p = PlaybackQualitySnapshot(
            sourceAccountID: Constants.jellyfinAccountID,
            itemID: "ep-1080",
            versionID: "ep-v-1080",
            width: Constants.fullHDWidth,
            height: Constants.fullHDHeight,
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            bitrateBps: Constants.tvCleanBitrateBps
        )
        let plexFourKEpisode = MediaItem(
            id: "plex-ep-4k",
            title: "Episode 1",
            kind: .episode,
            sourceAccountID: Constants.plexAccountID
        )
        let plexFourKVersion = MediaVersion(
            id: "ep-v-4k",
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            bitrate: Constants.tvUHDComparableBitrateBps,
            videoCodec: "hevc",
            videoRange: "HDR10",
            audioCodec: "eac3",
            audioChannels: 6,
            container: "mkv",
            sourceItemID: plexFourKEpisode.id,
            sourceAccountID: Constants.plexAccountID
        )
        let seerTVRequest = BetterVersionRequestInput(
            channel: .seer(
                tmdbID: Constants.seriesTMDBID,
                mediaType: "tv",
                serverName: "Seerr",
                availability: .unknown
            ),
            video: .fullHD1080p,
            audio: .bestAvailable,
            replacesExisting: false
        )

        let overClean1080p = BetterVersionRanker.evaluate(
            current: playingClean1080p,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.plexAccountID,
                    accountName: "Plex Home",
                    providerKind: .plex,
                    item: plexFourKEpisode,
                    version: plexFourKVersion
                )
            ],
            requests: [seerTVRequest],
            target: tvTarget,
            capabilities: fullDisplayCapabilities
        )
        XCTAssertFalse(overClean1080p.hasBetterOptions, "Clean 1080p satisfies the TV target and should not push 4K.")

        // Playing 720p promotes a 1080p copy.
        let playing720p = PlaybackQualitySnapshot(
            sourceAccountID: Constants.iptvAccountID,
            itemID: "ep-720",
            versionID: "ep-v-720",
            width: Constants.hdWidth,
            height: Constants.hdHeight,
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            bitrateBps: Constants.iptvBitrateBps
        )
        let plex1080Episode = MediaItem(
            id: "plex-ep-1080",
            title: "Episode 1",
            kind: .episode,
            sourceAccountID: Constants.plexAccountID
        )
        let plex1080Version = MediaVersion(
            id: "ep-v-1080-clean",
            width: Constants.fullHDWidth,
            height: Constants.fullHDHeight,
            bitrate: Constants.tvCleanBitrateBps,
            videoCodec: "h264",
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            container: "mkv",
            sourceItemID: plex1080Episode.id,
            sourceAccountID: Constants.plexAccountID
        )

        let over720p = BetterVersionRanker.evaluate(
            current: playing720p,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.plexAccountID,
                    accountName: "Plex Home",
                    providerKind: .plex,
                    item: plex1080Episode,
                    version: plex1080Version
                )
            ],
            requests: [],
            target: tvTarget,
            capabilities: fullDisplayCapabilities
        )
        XCTAssertEqual(over720p.candidates.count, 1)
        XCTAssertEqual(over720p.candidates.first?.meetsTarget, true)
        XCTAssertEqual(
            String(localized: try XCTUnwrap(over720p.candidates.first?.detailReason)),
            "Higher resolution available"
        )
    }

    // MARK: - Non-ISO filtering

    func testNonISOFilteringExcludesISOCandidatesAndPromotesNonISOOverPlayingISO() throws {
        let target = BetterVersionQualityTarget.defaultMovie

        // Playing 1080p MKV: exclude 4K ISO, promote 4K MKV.
        let playing1080pMKV = PlaybackQualitySnapshot(
            sourceAccountID: Constants.plexAccountID,
            itemID: "movie-mkv-1080",
            versionID: "v-1080",
            width: Constants.fullHDWidth,
            height: Constants.fullHDHeight,
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            bitrateBps: Constants.tvCleanBitrateBps,
            isDiscImage: false
        )
        let nasISOItem = MediaItem(id: "nas-iso", title: "Movie", kind: .movie, sourceAccountID: Constants.nasAccountID)
        let nasISOVersion = MediaVersion(
            id: "v-4k-iso",
            fileName: "Movie.2160p.iso",
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            bitrate: Constants.uhdRemuxBitrateBps,
            videoRange: "HDR10",
            audioCodec: "truehd",
            audioChannels: 8,
            container: "iso",
            sourceItemID: nasISOItem.id,
            sourceAccountID: Constants.nasAccountID
        )
        let nasMKVItem = MediaItem(id: "nas-mkv", title: "Movie", kind: .movie, sourceAccountID: Constants.nasAccountID)
        let nasMKVVersion = MediaVersion(
            id: "v-4k-mkv",
            fileName: "Movie.2160p.mkv",
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            bitrate: Constants.nasBitrateBps,
            videoRange: "HDR10",
            audioCodec: "eac3",
            audioChannels: 6,
            container: "mkv",
            sourceItemID: nasMKVItem.id,
            sourceAccountID: Constants.nasAccountID
        )

        let filtered = BetterVersionRanker.evaluate(
            current: playing1080pMKV,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.nasAccountID,
                    accountName: "NAS",
                    providerKind: .mediaShare,
                    item: nasISOItem,
                    version: nasISOVersion
                ),
                BetterVersionPlayableInput(
                    accountID: Constants.nasAccountID,
                    accountName: "NAS",
                    providerKind: .mediaShare,
                    item: nasMKVItem,
                    version: nasMKVVersion
                )
            ],
            requests: [],
            target: target,
            capabilities: fullDisplayCapabilities
        )
        XCTAssertEqual(filtered.candidates.count, 1)
        if case let .playCopy(_, _, item, versionID) = filtered.candidates[0].action {
            XCTAssertEqual(item.id, nasMKVItem.id)
            XCTAssertEqual(versionID, nasMKVVersion.id)
        } else {
            XCTFail("Expected playable MKV candidate.")
        }

        // Playing 4K ISO: promote non-ISO MKV copy with "Non-ISO copy available".
        let playingFourKISO = PlaybackQualitySnapshot(
            sourceAccountID: Constants.nasAccountID,
            itemID: nasISOItem.id,
            versionID: nasISOVersion.id,
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            videoRange: "HDR10",
            isHDR: true,
            audioCodec: "truehd",
            audioChannels: 8,
            bitrateBps: Constants.uhdRemuxBitrateBps,
            isDiscImage: true
        )
        let nonISOReplacement = BetterVersionRanker.evaluate(
            current: playingFourKISO,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.nasAccountID,
                    accountName: "NAS",
                    providerKind: .mediaShare,
                    item: nasMKVItem,
                    version: nasMKVVersion
                )
            ],
            requests: [],
            target: target,
            capabilities: fullDisplayCapabilities
        )
        let candidate = try XCTUnwrap(nonISOReplacement.candidates.first)
        XCTAssertEqual(String(localized: candidate.detailReason), "Non-ISO copy available")
    }

    // MARK: - IPTV live-probed snapshot & bitrate threshold

    func testLiveProbedIPTVSnapshotMergesFactsAndRespectsBitrateThreshold() throws {
        let iptvItem = MediaItem(
            id: "iptv-movie-1",
            title: "Arrival",
            kind: .movie,
            mediaInfo: nil,
            sourceAccountID: Constants.iptvAccountID
        )
        let probed = EngineProbedSourceFacts(
            range: .sdr,
            videoWidth: Constants.fullHDWidth,
            videoHeight: Constants.fullHDHeight,
            audioCodec: "eac3",
            audioChannels: 6,
            audioIsAtmos: false
        )
        let telemetry = EngineLiveTelemetry(
            statistics: EnginePlaybackStatistics(averageBitrate: Double(Constants.iptvBitrateBps))
        )

        let iptvSnapshot = PlaybackQualitySnapshot.from(
            item: iptvItem,
            probedFacts: probed,
            liveTelemetry: telemetry
        )
        XCTAssertEqual(iptvSnapshot.width, Constants.fullHDWidth)
        XCTAssertEqual(iptvSnapshot.height, Constants.fullHDHeight)
        XCTAssertEqual(iptvSnapshot.audioCodec, "eac3")
        XCTAssertEqual(iptvSnapshot.audioChannels, 6)
        XCTAssertEqual(iptvSnapshot.bitrateBps, Constants.iptvBitrateBps)
        XCTAssertTrue(iptvSnapshot.hasMeasuredQuality)

        let fallbackSnapshot = PlaybackQualitySnapshot.from(
            item: iptvItem,
            probedFacts: probed,
            liveTelemetry: nil,
            observedBitrateBps: Constants.iptvBitrateBps
        )
        XCTAssertEqual(fallbackSnapshot.bitrateBps, Constants.iptvBitrateBps)

        let nasItem = MediaItem(id: "nas-arrival", title: "Arrival", kind: .movie, sourceAccountID: Constants.nasAccountID)
        let nasHighBitrate = MediaVersion(
            id: "nas-24m",
            width: Constants.fullHDWidth,
            height: Constants.fullHDHeight,
            bitrate: Constants.nasBitrateBps,
            videoCodec: "h264",
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            container: "mkv",
            sourceItemID: nasItem.id,
            sourceAccountID: Constants.nasAccountID
        )
        let marginalBitrate = MediaVersion(
            id: "plex-5m",
            width: Constants.fullHDWidth,
            height: Constants.fullHDHeight,
            bitrate: Constants.belowThresholdBitrateBps,
            videoCodec: "h264",
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            container: "mkv",
            sourceItemID: "plex-arrival-5m",
            sourceAccountID: Constants.plexAccountID
        )
        let ratioOnlyBitrate = MediaVersion(
            id: "jf-5.5m",
            width: Constants.fullHDWidth,
            height: Constants.fullHDHeight,
            bitrate: Constants.ratioOnlyBitrateBps,
            videoCodec: "h264",
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            container: "mkv",
            sourceItemID: "jf-arrival-5.5m",
            sourceAccountID: Constants.jellyfinAccountID
        )

        let target = BetterVersionQualityTarget(
            video: .fullHD1080p,
            audio: .bestAvailable,
            preferHDR: false,
            excludeDiscImages: true
        )
        let result = BetterVersionRanker.evaluate(
            current: iptvSnapshot,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.nasAccountID,
                    accountName: "NAS",
                    providerKind: .mediaShare,
                    item: nasItem,
                    version: nasHighBitrate
                ),
                BetterVersionPlayableInput(
                    accountID: Constants.plexAccountID,
                    accountName: "Plex",
                    providerKind: .plex,
                    item: MediaItem(id: "plex-arrival-5m", title: "Arrival", kind: .movie, sourceAccountID: Constants.plexAccountID),
                    version: marginalBitrate
                ),
                BetterVersionPlayableInput(
                    accountID: Constants.jellyfinAccountID,
                    accountName: "Jellyfin",
                    providerKind: .jellyfin,
                    item: MediaItem(id: "jf-arrival-5.5m", title: "Arrival", kind: .movie, sourceAccountID: Constants.jellyfinAccountID),
                    version: ratioOnlyBitrate
                )
            ],
            requests: [],
            target: target,
            capabilities: fullDisplayCapabilities
        )

        XCTAssertEqual(result.candidates.count, 1)
        let winner = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(winner.sourceDisplayName, "NAS")
        XCTAssertEqual(String(localized: winner.detailReason), "Higher bitrate available")
    }

    // MARK: - Per-source cap & same-stream deduplication

    func testPerSourceCapAcrossMultipleServersSeerAndArr() {
        let current720p = PlaybackQualitySnapshot(
            sourceAccountID: Constants.iptvAccountID,
            itemID: "iptv-720",
            versionID: "v-720",
            width: Constants.hdWidth,
            height: Constants.hdHeight,
            videoRange: "SDR",
            audioCodec: "aac",
            audioChannels: 2,
            bitrateBps: Constants.iptvBitrateBps
        )

        func makePlayableInputs(accountID: String, accountName: String, kind: ProviderKind) -> [BetterVersionPlayableInput] {
            let specs: [(id: String, width: Int, height: Int, bitrate: Int, range: String)] = [
                ("4k-remux", Constants.uhdWidth, Constants.uhdHeight, Constants.uhdRemuxBitrateBps, "DOVI"),
                ("4k-web", Constants.uhdWidth, Constants.uhdHeight, Constants.nasBitrateBps, "HDR10"),
                ("1080p", Constants.fullHDWidth, Constants.fullHDHeight, Constants.tvCleanBitrateBps, "SDR")
            ]
            return specs.map { spec in
                let item = MediaItem(id: "\(accountID)-\(spec.id)", title: "Movie", kind: .movie, sourceAccountID: accountID)
                let version = MediaVersion(
                    id: "\(accountID)-v-\(spec.id)",
                    width: spec.width,
                    height: spec.height,
                    bitrate: spec.bitrate,
                    videoCodec: "hevc",
                    videoRange: spec.range,
                    audioCodec: "eac3",
                    audioChannels: 6,
                    container: "mkv",
                    sourceItemID: item.id,
                    sourceAccountID: accountID
                )
                return BetterVersionPlayableInput(
                    accountID: accountID,
                    accountName: accountName,
                    providerKind: kind,
                    item: item,
                    version: version
                )
            }
        }

        let playable = makePlayableInputs(accountID: Constants.nasAccountID, accountName: "NAS", kind: .mediaShare)
            + makePlayableInputs(accountID: Constants.plexAccountID, accountName: "Plex", kind: .plex)
            + makePlayableInputs(accountID: Constants.jellyfinAccountID, accountName: "Jellyfin", kind: .jellyfin)

        let ownedItem = MediaItem(id: "jf-owned", title: "Movie", kind: .movie, sourceAccountID: Constants.jellyfinAccountID)
        let requests: [BetterVersionRequestInput] = [
            BetterVersionRequestInput(
                channel: .seer(
                    tmdbID: Constants.movieTMDBID,
                    mediaType: "movie",
                    serverName: "Seerr",
                    availability: .unknown
                ),
                video: .uhd4K,
                audio: .bestAvailable,
                replacesExisting: false
            ),
            BetterVersionRequestInput(
                channel: .arrUpgrade(
                    managerID: Constants.radarrManagerID,
                    managerName: "Radarr",
                    item: ownedItem
                ),
                video: .uhd4K,
                audio: .bestAvailable,
                replacesExisting: true
            )
        ]

        let capTwo = BetterVersionRanker.evaluate(
            current: current720p,
            playable: playable,
            requests: requests,
            target: .defaultMovie,
            capabilities: fullDisplayCapabilities,
            maxOptionsPerSource: 2
        )
        for accountID in [Constants.nasAccountID, Constants.plexAccountID, Constants.jellyfinAccountID] {
            let group = capTwo.groups.first { $0.id == "account:\(accountID)" }
            XCTAssertEqual(group?.candidates.count, 2, "Expected top 2 for \(accountID)")
            XCTAssertEqual(group?.candidates.first?.id, "play:\(accountID):\(accountID)-4k-remux:\(accountID)-v-4k-remux")
        }
        XCTAssertEqual(capTwo.groups.first { $0.id == "seer" }?.candidates.count, 1)
        let arrGroup = capTwo.groups.first { $0.id == "arr:\(Constants.radarrManagerID)" }
        XCTAssertEqual(arrGroup?.candidates.count, 1)
        XCTAssertEqual(arrGroup?.candidates.first?.replacesExisting, true)

        let capOne = BetterVersionRanker.evaluate(
            current: current720p,
            playable: playable,
            requests: requests,
            target: .defaultMovie,
            capabilities: fullDisplayCapabilities,
            maxOptionsPerSource: 1
        )
        for accountID in [Constants.nasAccountID, Constants.plexAccountID, Constants.jellyfinAccountID] {
            let group = capOne.groups.first { $0.id == "account:\(accountID)" }
            XCTAssertEqual(group?.candidates.count, 1, "Expected top 1 for \(accountID)")
            XCTAssertEqual(group?.candidates.first?.id, "play:\(accountID):\(accountID)-4k-remux:\(accountID)-v-4k-remux")
        }
        XCTAssertEqual(capOne.groups.first { $0.id == "seer" }?.candidates.count, 1)
        XCTAssertEqual(capOne.groups.first { $0.id == "arr:\(Constants.radarrManagerID)" }?.candidates.count, 1)
    }

    func testSameCurrentlyPlayingStreamIsNeverRecommendedAgainstItself() {
        let playingItem = MediaItem(
            id: "plex-movie-1",
            title: "Inception",
            kind: .movie,
            sourceAccountID: Constants.plexAccountID,
            selectedVersionID: "v-active"
        )
        let sameVersion = MediaVersion(
            id: "v-active",
            width: Constants.uhdWidth,
            height: Constants.uhdHeight,
            bitrate: Constants.uhdRemuxBitrateBps,
            videoCodec: "hevc",
            videoRange: "DOVI",
            audioCodec: "truehd",
            audioChannels: 8,
            audioProfile: "Dolby Atmos",
            container: "mkv",
            sourceItemID: playingItem.id,
            sourceAccountID: Constants.plexAccountID
        )
        // Even if current snapshot has no measured quality yet, the identical stream must never be offered.
        let unprobedCurrent = PlaybackQualitySnapshot(
            sourceAccountID: Constants.plexAccountID,
            itemID: playingItem.id,
            versionID: sameVersion.id
        )
        let result = BetterVersionRanker.evaluate(
            current: unprobedCurrent,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.plexAccountID,
                    accountName: "Plex",
                    providerKind: .plex,
                    item: playingItem,
                    version: sameVersion
                )
            ],
            requests: [],
            target: .defaultMovie,
            capabilities: fullDisplayCapabilities
        )
        XCTAssertFalse(result.hasBetterOptions)

        // Also verify nil-version single-file match.
        let singleFileItem = MediaItem(
            id: "nas-single-1",
            title: "Inception",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                video: .init(width: Constants.uhdWidth, height: Constants.uhdHeight, videoRangeType: "HDR10")
            ),
            sourceAccountID: Constants.nasAccountID
        )
        let unprobedSingleCurrent = PlaybackQualitySnapshot(
            sourceAccountID: Constants.nasAccountID,
            itemID: singleFileItem.id,
            versionID: nil
        )
        let singleResult = BetterVersionRanker.evaluate(
            current: unprobedSingleCurrent,
            playable: [
                BetterVersionPlayableInput(
                    accountID: Constants.nasAccountID,
                    accountName: "NAS",
                    providerKind: .mediaShare,
                    item: singleFileItem,
                    version: nil
                )
            ],
            requests: [],
            target: .defaultMovie,
            capabilities: fullDisplayCapabilities
        )
        XCTAssertFalse(singleResult.hasBetterOptions)
    }
}
