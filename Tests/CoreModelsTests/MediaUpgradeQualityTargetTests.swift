import CoreModels
import XCTest

final class MediaUpgradeQualityTargetTests: XCTestCase {
    private let hd = MediaVersion(id: "hd", width: 1280, height: 720)
    private let fullHD = MediaVersion(id: "full-hd", width: 1920, height: 804)
    private let ultraHD = MediaVersion(id: "ultra-hd", width: 3840, height: 1600)

    func testOwnedInventoryIgnoresMatchingCopiesFromInactiveAccountsAndOtherKinds() {
        let target = MediaUpgradeQualityTarget(video: .uhd4K, audio: .bestAvailable)
        var episode = MediaItem(id: "ep", title: "Episode", kind: .episode,
                                sourceAccountID: "plex", versions: [fullHD])
        let matching = MediaSourceRef(accountID: "jellyfin", itemID: "other-ep", kind: .episode, versions: [ultraHD])
        let wrongKind = MediaSourceRef(accountID: "plex", itemID: "show", kind: .series, versions: [ultraHD])
        XCTAssertEqual(target.assess(of: episode, additionalSources: [matching, wrongKind], activeAccountIDs: ["plex"]), .belowTarget)
        XCTAssertEqual(target.assess(of: episode, additionalSources: [matching], activeAccountIDs: ["plex", "jellyfin"]), .meetsTarget)
        XCTAssertEqual(target.assess(of: episode, additionalSources: [matching], activeAccountIDs: ["jellyfin"]), .unknown)
        episode.locallyValidatedPlayableSource = false
        XCTAssertEqual(target.assess(of: episode, activeAccountIDs: ["plex"]), .unknown)
    }

    func testHomeListItemCanUseItsOwnMediaInfoWithoutVersionInventory() {
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie,
                              mediaInfo: .init(video: .init(width: 1920, height: 1080)), sourceAccountID: "plex")
        let target = MediaUpgradeQualityTarget(video: .uhd4K, audio: .bestAvailable)
        XCTAssertEqual(target.assess(of: movie, activeAccountIDs: ["plex"]), .belowTarget)
    }

    func testExplicitResolutionIsAMinimumTierAndUsesCroppedWidth() {
        let target = MediaUpgradeQualityTarget(video: .fullHD1080p, audio: .bestAvailable)

        XCTAssertEqual(target.assess(ofAccessibleCopies: [hd]), .belowTarget)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [fullHD]), .meetsTarget)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [ultraHD]), .meetsTarget)
    }

    func testBestAvailableUsesNamedDefaultInsteadOfHighestProfile() {
        let catalog = MediaRequestQualityCatalog(
            profiles: [.init(id: 1, name: "Plozz 1080p"), .init(id: 2, name: "Plozz 4K")],
            defaultProfileID: 1
        )
        let target = MediaUpgradeQualityTarget(video: .bestAvailable, audio: .bestAvailable, catalog: catalog)

        XCTAssertEqual(target.assess(ofAccessibleCopies: [hd]), .belowTarget)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [fullHD]), .meetsTarget)
    }

    func testUnidentifiableDefaultDoesNotBecomeAFourKTarget() {
        for name in ["Any", "4K / 1080p"] {
            let catalog = MediaRequestQualityCatalog(
                profiles: [.init(id: 1, name: name), .init(id: 2, name: "Ultra-HD")],
                defaultProfileID: 1
            )
            let target = MediaUpgradeQualityTarget(video: .bestAvailable, audio: .bestAvailable, catalog: catalog)
            XCTAssertEqual(target.assess(ofAccessibleCopies: [hd]), .unknown, name)
        }
        let noCatalog = MediaUpgradeQualityTarget(video: .bestAvailable, audio: .bestAvailable)
        XCTAssertEqual(noCatalog.assess(ofAccessibleCopies: [hd]), .unknown)
    }

    func testBestAvailableWithSpecificAudioUsesTheResolvedProfilesResolution() {
        let catalog = MediaRequestQualityCatalog(
            profiles: [.init(id: 1, name: "Any"), .init(id: 2, name: "1080p Atmos")],
            defaultProfileID: 1
        )
        let target = MediaUpgradeQualityTarget(video: .bestAvailable, audio: .dolbyAtmos, catalog: catalog)
        var low = hd
        low.audioProfile = "Atmos"
        var match = fullHD
        match.audioProfile = "Atmos"

        XCTAssertEqual(target.assess(ofAccessibleCopies: [low]), .belowTarget)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [match]), .meetsTarget)
    }

    func testOnlyRealEvidenceCanEstablishAShortfall() {
        let target = MediaUpgradeQualityTarget(video: .uhd4K, audio: .dolbyAtmos)
        let unknown = MediaVersion(id: "unknown", width: 0, height: -1, audioCodec: "unknown", audioChannels: 8)
        var pictureOnly = ultraHD
        pictureOnly.audioCodec = "eac3" // May carry Atmos; the object-audio profile is not reported.
        var soundMismatch = unknown
        soundMismatch.audioCodec = "aac"

        XCTAssertEqual(target.assess(ofAccessibleCopies: []), .unknown)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [unknown, pictureOnly]), .unknown)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [unknown, hd]), .belowTarget)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [soundMismatch]), .belowTarget)
    }

    func testAnyMatchingCopySuppressesABelowTargetResultButCopiesCannotCombine() {
        let target = MediaUpgradeQualityTarget(video: .uhd4K, audio: .dolbyAtmos)
        var pictureOnly = ultraHD.qualified(accountID: "plex", itemID: "movie-1")
        pictureOnly.audioCodec = "aac"
        var soundOnly = fullHD.qualified(accountID: "plex", itemID: "movie-1")
        soundOnly.audioCodec = "truehd"
        soundOnly.audioProfile = "Dolby Atmos"
        let match = MediaVersion(
            id: "second-copy", sourceItemID: "movie-2", sourceAccountID: "jellyfin",
            sourceMetadata: .init(video: .init(width: 3840), audio: .init(codec: "eac3", profile: "JOC"))
        )

        XCTAssertEqual(target.assess(ofAccessibleCopies: [pictureOnly, soundOnly]), .belowTarget)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [pictureOnly, soundOnly, match]), .meetsTarget)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [match, pictureOnly, soundOnly]), .meetsTarget)
    }

    func testExternalLinksDoNotCountAsMatchingFiles() {
        let target = MediaUpgradeQualityTarget(video: .uhd4K, audio: .bestAvailable)
        var link = ultraHD
        link.container = "strmlnk"

        XCTAssertEqual(target.assess(ofAccessibleCopies: [link]), .unknown)
        XCTAssertEqual(target.assess(ofAccessibleCopies: [fullHD, link]), .belowTarget)
    }

    func testSpecificAudioUsesFormatEvidenceNotChannelCountOrGenericDTSHD() {
        let cases: [(MediaRequestAudio, String, String?, MediaUpgradeQualityTarget.Assessment)] = [
            (.trueHD, "mlp", nil, .meetsTarget),
            (.trueHD, "ac-3", nil, .belowTarget),
            (.dolbyAtmos, "ec-3", "Dolby Digital Plus JOC", .meetsTarget),
            (.dtsX, "dca", "DTS:X IMAX", .meetsTarget),
            (.dtsX, "dts", nil, .unknown),
            (.dtsHDMA, "dca", "DTS-HD Master Audio", .meetsTarget),
            (.dtsHDMA, "dca-ma", nil, .meetsTarget),
            (.dtsHDMA, "dts", "DTS-HD", .unknown),
            (.dtsHDMA, "dts", "DTS-HD HRA", .belowTarget),
        ]
        for (format, codec, profile, expected) in cases {
            let target = MediaUpgradeQualityTarget(video: .bestAvailable, audio: format)
            let copy = MediaVersion(id: "file", audioCodec: codec, audioChannels: 8, audioProfile: profile)
            XCTAssertEqual(target.assess(ofAccessibleCopies: [copy]), expected, "\(format): \(codec), \(profile ?? "nil")")
        }
    }
}
