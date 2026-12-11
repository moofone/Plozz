@testable import CoreModels
import XCTest

final class MediaRequestVideoTests: XCTestCase {
    func testProfileNamesMapToOneResolution() {
        XCTAssertEqual(MediaRequestVideo.resolution(forProfileName: "Plozz 4K"), .uhd4K)
        XCTAssertEqual(MediaRequestVideo.resolution(forProfileName: "Ultra-HD"), .uhd4K)
        XCTAssertEqual(MediaRequestVideo.resolution(forProfileName: "Remux-2160p"), .uhd4K)
        XCTAssertEqual(MediaRequestVideo.resolution(forProfileName: "UHD Bluray"), .uhd4K)
        XCTAssertEqual(MediaRequestVideo.resolution(forProfileName: "Plozz 1080p · Atmos"), .fullHD1080p)
        XCTAssertEqual(MediaRequestVideo.resolution(forProfileName: "HD-720p"), .hd720p)
        XCTAssertNil(MediaRequestVideo.resolution(forProfileName: "HD - 720p/1080p"), "Two resolutions name none")
        XCTAssertNil(MediaRequestVideo.resolution(forProfileName: "Any"))
        XCTAssertNil(MediaRequestVideo.resolution(forProfileName: "Best audio"))
    }

    /// The live server's Radarr profiles, with "Plozz 4K" as the Seerr default.
    private let radarr = MediaRequestQualityCatalog(profiles: [
        .init(id: 1, name: "Any"), .init(id: 2, name: "SD"), .init(id: 3, name: "HD-720p"),
        .init(id: 4, name: "HD-1080p"), .init(id: 5, name: "Ultra-HD"), .init(id: 6, name: "HD - 720p/1080p"),
        .init(id: 7, name: "Plozz 720p"), .init(id: 8, name: "Plozz 1080p"), .init(id: 9, name: "Plozz 4K"),
        .init(id: 10, name: "Plozz 1080p · Atmos"), .init(id: 11, name: "Plozz 1080p · TrueHD"),
        .init(id: 12, name: "Plozz 1080p · DTS-HD MA"), .init(id: 13, name: "Plozz 1080p · DTS:X"),
    ], defaultProfileID: 9)

    func testBestAvailableIsTheDefaultProfilesResolutionAndLeavesItOutOfTheMenu() {
        XCTAssertEqual(radarr.bestAvailableVideo, .uhd4K)
        XCTAssertEqual(radarr.videoChoices, [.bestAvailable, .fullHD1080p, .hd720p])
        XCTAssertEqual(radarr.resolve(video: .bestAvailable, audio: .bestAvailable), .serverDefault)
        XCTAssertEqual(radarr.resolve(video: .uhd4K, audio: .bestAvailable), .serverDefault)
    }

    func testSpecificResolutionPrefersTheDefaultProfilesFamily() {
        XCTAssertEqual(radarr.resolve(video: .fullHD1080p, audio: .bestAvailable), .profile(.init(id: 8, name: "Plozz 1080p")))
        XCTAssertEqual(radarr.resolve(video: .hd720p, audio: .bestAvailable), .profile(.init(id: 7, name: "Plozz 720p")))

        let hdDefault = MediaRequestQualityCatalog(profiles: radarr.profiles, defaultProfileID: 8)
        XCTAssertEqual(hdDefault.videoChoices, [.bestAvailable, .uhd4K, .hd720p])
        XCTAssertEqual(
            hdDefault.resolve(video: .uhd4K, audio: .bestAvailable), .profile(.init(id: 9, name: "Plozz 4K")),
            "Plozz 4K, not the earlier Ultra-HD, when the default is Plozz 1080p"
        )
    }

    func testAudioFormatsAreOfferedOnlyAtResolutionsThatHaveThem() {
        XCTAssertEqual(radarr.audioChoices(for: .bestAvailable), [.bestAvailable], "No 4K audio profiles")
        XCTAssertEqual(radarr.resolve(video: .bestAvailable, audio: .dolbyAtmos), .missing)
        XCTAssertEqual(radarr.audioChoices(for: .fullHD1080p), [.bestAvailable, .dolbyAtmos, .trueHD, .dtsX, .dtsHDMA])
        XCTAssertEqual(
            radarr.resolve(video: .fullHD1080p, audio: .dolbyAtmos), .profile(.init(id: 10, name: "Plozz 1080p · Atmos"))
        )
        XCTAssertEqual(radarr.audioChoices(for: .hd720p), [.bestAvailable])
    }

    func testDefaultWithoutAResolutionKeepsAudioLookupAcrossResolutions() {
        let catalog = MediaRequestQualityCatalog(profiles: [
            .init(id: 4, name: "Best audio"), .init(id: 9, name: "1080p · Atmos"), .init(id: 11, name: "DTS-HD MA"),
        ], defaultProfileID: 4)
        XCTAssertNil(catalog.bestAvailableVideo)
        XCTAssertEqual(catalog.videoChoices, [.bestAvailable], "No profile names only a resolution")
        XCTAssertEqual(catalog.audioChoices(for: .bestAvailable), [.bestAvailable, .dolbyAtmos, .dtsHDMA])
    }

    /// The live server today: "Plozz Best" is the default and the audio
    /// profiles name no resolution.
    private let plozzBest = MediaRequestQualityCatalog(profiles: [
        .init(id: 1, name: "Any"), .init(id: 2, name: "SD"), .init(id: 3, name: "HD-720p"),
        .init(id: 4, name: "HD-1080p"), .init(id: 5, name: "Ultra-HD"), .init(id: 6, name: "HD - 720p/1080p"),
        .init(id: 7, name: "Plozz 720p"), .init(id: 8, name: "Plozz 1080p"), .init(id: 9, name: "Plozz 4K"),
        .init(id: 10, name: "Plozz Best · Atmos"), .init(id: 11, name: "Plozz Best · TrueHD"),
        .init(id: 12, name: "Plozz Best · DTS-HD MA"), .init(id: 13, name: "Plozz Best · DTS:X"),
        .init(id: 14, name: "Plozz Best"),
    ], defaultProfileID: 14)

    func testLivePlozzBestCatalogUsesPlozzProfilesNotBuiltIns() {
        XCTAssertNil(plozzBest.bestAvailableVideo)
        XCTAssertEqual(plozzBest.videoChoices, [.bestAvailable, .uhd4K, .fullHD1080p, .hd720p])
        XCTAssertEqual(plozzBest.resolve(video: .uhd4K, audio: .bestAvailable), .profile(.init(id: 9, name: "Plozz 4K")))
        XCTAssertEqual(plozzBest.resolve(video: .fullHD1080p, audio: .bestAvailable), .profile(.init(id: 8, name: "Plozz 1080p")))
        XCTAssertEqual(plozzBest.resolve(video: .hd720p, audio: .bestAvailable), .profile(.init(id: 7, name: "Plozz 720p")))
        XCTAssertEqual(plozzBest.resolve(video: .bestAvailable, audio: .bestAvailable), .serverDefault)
    }

    func testLivePlozzBestCatalogOffersAudioOnlyWithBestAvailable() {
        XCTAssertEqual(plozzBest.audioChoices(for: .bestAvailable), [.bestAvailable, .dolbyAtmos, .trueHD, .dtsX, .dtsHDMA])
        XCTAssertEqual(
            plozzBest.resolve(video: .bestAvailable, audio: .dolbyAtmos), .profile(.init(id: 10, name: "Plozz Best · Atmos"))
        )
        XCTAssertEqual(
            plozzBest.resolve(video: .bestAvailable, audio: .dtsX), .profile(.init(id: 13, name: "Plozz Best · DTS:X"))
        )
        XCTAssertEqual(plozzBest.audioChoices(for: .fullHD1080p), [.bestAvailable])
        XCTAssertEqual(plozzBest.resolve(video: .uhd4K, audio: .dolbyAtmos), .missing)
    }

    func testServerWithoutAFamilyMatchesBuiltInProfiles() {
        let builtIns = MediaRequestQualityCatalog(profiles: [
            .init(id: 1, name: "Any"), .init(id: 3, name: "HD-720p"), .init(id: 4, name: "HD-1080p"),
            .init(id: 5, name: "Ultra-HD"), .init(id: 6, name: "HD - 720p/1080p"),
        ], defaultProfileID: 4)
        XCTAssertEqual(builtIns.bestAvailableVideo, .fullHD1080p)
        XCTAssertEqual(builtIns.videoChoices, [.bestAvailable, .uhd4K, .hd720p])
        XCTAssertEqual(builtIns.resolve(video: .uhd4K, audio: .bestAvailable), .profile(.init(id: 5, name: "Ultra-HD")))
        XCTAssertEqual(builtIns.resolve(video: .hd720p, audio: .bestAvailable), .profile(.init(id: 3, name: "HD-720p")))
    }

    func testFamilyWordSkipsQualityWords() {
        XCTAssertEqual(MediaRequestQualityCatalog.familyWord(of: "Plozz Best"), "plozz")
        XCTAssertNil(MediaRequestQualityCatalog.familyWord(of: "HD-1080p"))
        XCTAssertNil(MediaRequestQualityCatalog.familyWord(of: "Ultra-HD"))
        XCTAssertNil(MediaRequestQualityCatalog.familyWord(of: "Any"))
        XCTAssertNil(MediaRequestQualityCatalog.familyWord(of: "4K Remux"))
    }

    func testResolutionsReadAsUpToAndShortenToTheResolution() {
        XCTAssertEqual(String(localized: MediaRequestVideo.uhd4K.title), "Up to 4K")
        XCTAssertEqual(String(localized: MediaRequestVideo.fullHD1080p.title), "Up to 1080p")
        XCTAssertEqual(MediaRequestVideo.hd720p.shortTitle.map { String(localized: $0) }, "720p")
        XCTAssertNil(MediaRequestVideo.bestAvailable.shortTitle)
    }

    func testPickingAVideoSwapsInItsAudioChoicesAndDropsAMissingPick() {
        var state = MediaRequestAudioState(
            choices: [.bestAvailable, .dolbyAtmos], selected: .dolbyAtmos,
            videoChoices: radarr.videoChoices, selectedVideo: .fullHD1080p, bestAvailableVideo: .uhd4K,
            audioChoicesByVideo: [.bestAvailable: [.bestAvailable], .fullHD1080p: [.bestAvailable, .dolbyAtmos]]
        )
        XCTAssertEqual(state.effectiveVideo, .fullHD1080p)

        XCTAssertEqual(state.selectVideo(.bestAvailable), .bestAvailable)
        XCTAssertEqual(state.choices, [.bestAvailable])
        XCTAssertEqual(state.effectiveVideo, .uhd4K)
        XCTAssertFalse(state.offersChoice)
        XCTAssertTrue(state.offersVideoChoice)
    }
}
