import CoreModels
import XCTest

/// Request audio formats are Radarr profiles found by name.
final class MediaRequestAudioTests: XCTestCase {
    func testFormatsMatchProfileNamesIgnoringCaseAndPunctuation() {
        XCTAssertTrue(MediaRequestAudio.dolbyAtmos.matches(profileName: "1080p · Atmos"))
        XCTAssertTrue(MediaRequestAudio.trueHD.matches(profileName: "True-HD"))
        XCTAssertTrue(MediaRequestAudio.dtsX.matches(profileName: "DTS:X"))
        XCTAssertTrue(MediaRequestAudio.dtsX.matches(profileName: "dts-x 2160p"))
        XCTAssertTrue(MediaRequestAudio.dtsHDMA.matches(profileName: "DTS-HD MA"))
        XCTAssertFalse(MediaRequestAudio.dtsHDMA.matches(profileName: "DTS:X"))
        XCTAssertFalse(MediaRequestAudio.dolbyAtmos.matches(profileName: "HD-1080p"))
    }

    func testAtmosProfileIsNotAlsoTheTrueHDProfile() {
        XCTAssertTrue(MediaRequestAudio.dolbyAtmos.matches(profileName: "TrueHD Atmos"))
        XCTAssertFalse(MediaRequestAudio.trueHD.matches(profileName: "TrueHD Atmos"))
        XCTAssertEqual(MediaRequestAudio.audio(forProfileName: "TrueHD Atmos"), .dolbyAtmos)
    }

    func testBestAvailableNeverMatchesAProfileAndIsTheFallback() {
        XCTAssertFalse(MediaRequestAudio.bestAvailable.matches(profileName: "Best Available"))
        XCTAssertEqual(MediaRequestAudio.audio(forProfileName: "HD-1080p"), .bestAvailable)
    }

    func testChoicesListBestAvailableThenFormatsWithAProfileInMenuOrder() {
        XCTAssertEqual(
            MediaRequestAudio.choices(profileNames: ["HD-1080p", "DTS-HD MA", "Atmos"]),
            [.bestAvailable, .dolbyAtmos, .dtsHDMA]
        )
        let none = MediaRequestAudioState(
            choices: MediaRequestAudio.choices(profileNames: ["HD-1080p"]), selected: .bestAvailable
        )
        XCTAssertEqual(none.choices, [.bestAvailable])
        XCTAssertFalse(none.offersChoice)
    }

    func testOnlyAPendingRequestForASpecificFormatCanSwitchToBestAvailable() {
        XCTAssertTrue(MediaRequestAudioState(
            choices: [], selected: .bestAvailable, requested: .dolbyAtmos, requestIsPending: true
        ).canSwitchToBestAvailable)
        XCTAssertFalse(MediaRequestAudioState(choices: [], selected: .bestAvailable, requested: .dolbyAtmos)
            .canSwitchToBestAvailable, "Seerr won't change an approved request")
        XCTAssertFalse(MediaRequestAudioState(choices: [], selected: .bestAvailable, requested: .bestAvailable)
            .canSwitchToBestAvailable)
        XCTAssertFalse(MediaRequestAudioState(choices: [], selected: .dolbyAtmos).canSwitchToBestAvailable)
    }
}
