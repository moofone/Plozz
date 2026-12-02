import Foundation
@testable import SonosControl
import XCTest

private let arcUltra = SonosSpeaker(uuid: "RINCON_TEST01400", host: "192.0.2.10",
                                    model: "Sonos Arc Ultra", roomName: "Living Room")
private let arc = SonosSpeaker(uuid: "RINCON_ARC01400", host: "192.0.2.12", model: "Sonos Arc", roomName: "Den")

final class SonosSoundControlTests: XCTestCase {
    func testEveryControlReadsAndWritesItsWireSetting() async throws {
        let speaker = FakeSpeaker(volume: 10)
        speaker.sound = FakeSpeaker.arcUltraSound
        let transport = FakeSonosTransport { speaker.respond($0) }
        let client = SonosSpeakerClient(speaker: arcUltra, transport: transport)
        for control in SonosSoundControl.allCases where control != .speechEnhancementBasic {
            let value = control.choices.upperBound
            try await client.write(control, value)
            let read = try await client.read(control)
            XCTAssertEqual(read, value, "\(control)")
        }
        XCTAssertEqual(speaker.soundValue("AudioDelay"), 5)
        XCTAssertEqual(speaker.soundValue("Bass"), 10)
        XCTAssertEqual(speaker.soundValue("SubGain"), 15)
        XCTAssertEqual(speaker.volume, 10, "sound settings never touch volume")
    }

    func testOutOfRangeWriteIsRejectedBeforeAnyRequest() async {
        let speaker = FakeSpeaker(volume: 10)
        speaker.sound = FakeSpeaker.arcUltraSound
        let transport = FakeSonosTransport { speaker.respond($0) }
        let client = SonosSpeakerClient(speaker: arcUltra, transport: transport)
        for (control, value) in [(SonosSoundControl.subLevel, 16), (.bass, -11), (.dialogSync, 6), (.nightSound, 2)] {
            do {
                try await client.write(control, value)
                XCTFail("\(control) \(value) accepted")
            } catch {}
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testProbeFindsOnlyWhatTheModelHasAndAnswers() async {
        let speaker = FakeSpeaker(volume: 10)
        speaker.sound = FakeSpeaker.arcUltraSound
        let transport = FakeSonosTransport { speaker.respond($0) }
        let found = await SonosSpeakerClient(speaker: arcUltra, transport: transport).probeControls()
        XCTAssertEqual(Set(found.keys), Set(SonosSoundControl.allCases).subtracting([.speechEnhancementBasic]))
        XCTAssertTrue(Set(transport.actions).isSubset(of: ["GetEQ", "GetBass", "GetTreble", "GetLoudness"]), "probe is read-only")
    }

    func testModelRules() {
        XCTAssertTrue(SonosSoundControl.speechEnhancementLevel.applies(toModel: "Sonos Arc Ultra"))
        XCTAssertFalse(SonosSoundControl.speechEnhancementLevel.applies(toModel: "Sonos Arc"))
        XCTAssertTrue(SonosSoundControl.speechEnhancementBasic.applies(toModel: "Sonos Arc"))
        XCTAssertTrue(SonosSoundControl.heightLevel.applies(toModel: "Sonos Arc"))
        XCTAssertFalse(SonosSoundControl.heightLevel.applies(toModel: "Sonos Play:5"), "Play:5 answers but has no height")
        XCTAssertFalse(SonosSoundControl.nightSound.applies(toModel: "Sonos Play:5"))
        XCTAssertTrue(SonosSoundControl.bass.applies(toModel: "Sonos Play:5"))
    }
}

final class SonosSoundTargetsTests: XCTestCase {
    private func device(_ profiles: [SonosContentCategory: SonosSoundProfile], night: SonosNightProfile = .init()) -> SonosDeviceProfiles {
        SonosDeviceProfiles(isEnabled: true, profiles: profiles, night: night)
    }

    func testDisabledOrNothingPlayingResolvesToNothing() {
        let movie = SonosSoundProfile(isEnabled: true, controls: [.nightSound: 1])
        var profiles = device([.movies: movie])
        XCTAssertEqual(SonosSoundTargets.resolve(profiles, category: nil, minuteOfDay: 600, maximumVolume: 40), .none)
        profiles.isEnabled = false
        XCTAssertEqual(SonosSoundTargets.resolve(profiles, category: .movies, minuteOfDay: 600, maximumVolume: 40), .none)
        let off = device([.movies: SonosSoundProfile(isEnabled: false, controls: [.nightSound: 1])])
        XCTAssertEqual(SonosSoundTargets.resolve(off, category: .movies, minuteOfDay: 600, maximumVolume: 40), .none)
    }

    func testNightLayersOnTopInsideItsWindowOnly() {
        let movie = SonosSoundProfile(isEnabled: true, controls: [.speechEnhancementLevel: 1, .subLevel: 2], startVolume: 30)
        let night = SonosNightProfile(profile: SonosSoundProfile(isEnabled: true, controls: [.speechEnhancementLevel: 3, .nightSound: 1],
                                                                 volumeLimit: 20),
                                      startMinute: 22 * 60, endMinute: 7 * 60)
        let profiles = device([.movies: movie], night: night)
        let day = SonosSoundTargets.resolve(profiles, category: .movies, minuteOfDay: 12 * 60, maximumVolume: 40)
        XCTAssertEqual(day.controls, [.speechEnhancementLevel: 1, .subLevel: 2])
        XCTAssertEqual(day.startVolume, 30)
        let late = SonosSoundTargets.resolve(profiles, category: .movies, minuteOfDay: 23 * 60, maximumVolume: 40)
        XCTAssertEqual(late.controls, [.speechEnhancementLevel: 3, .subLevel: 2, .nightSound: 1])
        XCTAssertEqual(late.volumeLimit, 20)
        XCTAssertEqual(late.startVolume, 20, "start volume never exceeds the active limit")
        let early = SonosSoundTargets.resolve(profiles, category: .movies, minuteOfDay: 6 * 60, maximumVolume: 40)
        XCTAssertEqual(early.controls[.nightSound], 1, "window crosses midnight")
    }

    func testGlobalMaximumCapsEveryVolume() {
        let movie = SonosSoundProfile(isEnabled: true, startVolume: 90, volumeLimit: 80)
        let targets = SonosSoundTargets.resolve(device([.movies: movie]), category: .movies, minuteOfDay: 0, maximumVolume: 35)
        XCTAssertEqual(targets.startVolume, 35)
        XCTAssertEqual(targets.volumeLimit, 35)
    }

    func testUnsupportedControlsAreDropped() {
        var profiles = device([.movies: SonosSoundProfile(isEnabled: true, controls: [.heightLevel: 3, .bass: 2])])
        profiles.supportedControls = [.bass]
        let targets = SonosSoundTargets.resolve(profiles, category: .movies, minuteOfDay: 0, maximumVolume: 40)
        XCTAssertEqual(targets.controls, [.bass: 2])
    }

    func testProfilesArePerSpeakerAndRoundTrip() throws {
        var settings = SonosVolumeSettings(isEnabled: true, speaker: arcUltra)
        settings.activeProfiles.isEnabled = true
        settings.activeProfiles.profiles[.movies] = SonosSoundProfile(isEnabled: true, controls: [.speechEnhancementLevel: 2])
        settings.speaker = arc
        XCTAssertFalse(settings.activeProfiles.isEnabled, "another speaker has its own profiles")
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(SonosVolumeSettings.self, from: data)
        XCTAssertEqual(decoded.deviceProfiles[arcUltra.uuid]?.profile(.movies).controls, [.speechEnhancementLevel: 2])
    }

    func testUnknownStoredControlsAreIgnored() throws {
        let json = #"{"isEnabled":true,"controls":{"nightSound":1,"futureThing":3,"bass":99}}"#
        let profile = try JSONDecoder().decode(SonosSoundProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.controls, [.nightSound: 1], "unknown names and out-of-range values dropped")
    }
}

@MainActor
final class SonosSoundSessionTests: XCTestCase {
    private var speaker: FakeSpeaker!
    private var transport: FakeSonosTransport!
    private var store: SonosSoundRestoreStore!
    private var clock = Date(timeIntervalSince1970: 0)

    override func setUp() async throws {
        speaker = FakeSpeaker(volume: 12)
        speaker.sound = FakeSpeaker.arcUltraSound
        let fake = speaker!
        transport = FakeSonosTransport { fake.respond($0) }
        store = SonosSoundRestoreStore(defaults: UserDefaults(suiteName: "SonosSession-\(UUID())")!)
    }

    private func settings(movie: SonosSoundProfile, night: SonosNightProfile = .init(), maximum: Int = 40) -> SonosVolumeSettings {
        var settings = SonosVolumeSettings(isEnabled: true, speaker: arcUltra, maximumVolume: maximum)
        settings.activeProfiles = SonosDeviceProfiles(isEnabled: true, profiles: [.movies: movie], night: night)
        return settings
    }

    private func session(_ settings: SonosVolumeSettings) -> SonosSoundSession {
        let transport = transport!
        return SonosSoundSession(
            settings: settings, store: store,
            makeClient: { SonosSpeakerClient(speaker: $0, transport: transport) },
            now: { [unowned self] in self.clock }, sleep: { _ in }
        )
    }

    private let speechMedium = SonosSoundProfile(isEnabled: true, controls: [.speechEnhancement: 1, .speechEnhancementLevel: 2, .nightSound: 1])

    func testAppliesOnStartAndRestoresOnStop() async {
        let session = session(settings(movie: speechMedium))
        await session.playbackStarted(.movies).value
        XCTAssertEqual(speaker.soundValue("SpeechEnhanceEnabled"), 1)
        XCTAssertEqual(speaker.soundValue("DialogLevel"), 2)
        XCTAssertEqual(speaker.soundValue("NightMode"), 1)
        XCTAssertNotNil(store.load(), "originals persisted while applied")
        await session.playbackEnded().value
        XCTAssertEqual(speaker.soundValue("SpeechEnhanceEnabled"), 0)
        XCTAssertEqual(speaker.soundValue("DialogLevel"), 1)
        XCTAssertEqual(speaker.soundValue("NightMode"), 0)
        XCTAssertNil(store.load())
        XCTAssertEqual(speaker.volume, 12)
    }

    func testLevelIsWrittenBeforeSwitch() async {
        let session = session(settings(movie: speechMedium))
        await session.playbackStarted(.movies).value
        let writes = transport.requests.filter { $0.soapAction.contains("SetEQ") }
            .compactMap { FakeSpeaker.value("EQType", in: $0.body) }
        XCTAssertLessThan(writes.firstIndex(of: "DialogLevel")!, writes.firstIndex(of: "SpeechEnhanceEnabled")!)
    }

    func testUserChangeDuringPlaybackIsKept() async {
        let session = session(settings(movie: speechMedium))
        await session.playbackStarted(.movies).value
        speaker.setSound("NightMode", 0) // user turned Night Sound off in the Sonos app
        speaker.setSound("DialogLevel", 4) // and chose Max
        await session.playbackEnded().value
        XCTAssertEqual(speaker.soundValue("NightMode"), 0)
        XCTAssertEqual(speaker.soundValue("DialogLevel"), 4, "user's level kept")
        XCTAssertEqual(speaker.soundValue("SpeechEnhanceEnabled"), 0, "untouched setting restored")
        XCTAssertNil(store.load())
    }

    func testUnrelatedContentChangesNothing() async {
        let session = session(settings(movie: speechMedium))
        await session.playbackStarted(.tvShows).value
        XCTAssertFalse(transport.actions.contains { $0.hasPrefix("Set") })
        XCTAssertNil(store.load())
    }

    func testContentChangeRestoresWhatTheNewProfileDoesNotSet() async {
        var settings = settings(movie: speechMedium)
        settings.activeProfiles.profiles[.tvShows] = SonosSoundProfile(isEnabled: true, controls: [.nightSound: 1])
        let session = session(settings)
        await session.playbackStarted(.movies).value
        await session.playbackStarted(.tvShows).value
        XCTAssertEqual(speaker.soundValue("NightMode"), 1)
        XCTAssertEqual(speaker.soundValue("SpeechEnhanceEnabled"), 0)
        XCTAssertEqual(speaker.soundValue("DialogLevel"), 1)
        await session.playbackEnded().value
        XCTAssertEqual(speaker.soundValue("NightMode"), 0, "original from before the first profile")
    }

    func testSuspendRestoresAndResumeReapplies() async {
        let session = session(settings(movie: speechMedium))
        await session.playbackStarted(.movies).value
        await session.appWillSuspend().value
        XCTAssertEqual(speaker.soundValue("SpeechEnhanceEnabled"), 0)
        await session.appDidResume().value
        XCTAssertEqual(speaker.soundValue("SpeechEnhanceEnabled"), 1)
    }

    func testMissedRestoreIsFinishedOnNextLaunch() async {
        await session(settings(movie: speechMedium)).playbackStarted(.movies).value
        // App killed here: a fresh session at launch, nothing playing.
        let relaunched = session(settings(movie: speechMedium))
        await relaunched.appDidResume().value
        XCTAssertEqual(speaker.soundValue("SpeechEnhanceEnabled"), 0)
        XCTAssertEqual(speaker.soundValue("NightMode"), 0)
        XCTAssertNil(store.load())
    }

    func testUnreachableSpeakerKeepsRecordForLater() async {
        let session = session(settings(movie: speechMedium))
        await session.playbackStarted(.movies).value
        speaker.isUnreachable = true
        await session.playbackEnded().value
        XCTAssertNotNil(store.load())
        speaker.isUnreachable = false
        await session.appDidResume().value
        XCTAssertEqual(speaker.soundValue("NightMode"), 0)
        XCTAssertNil(store.load())
    }

    func testFastStartStopConvergesOnRestored() async {
        let session = session(settings(movie: speechMedium))
        session.playbackStarted(.movies)
        await session.playbackEnded().value
        XCTAssertEqual(speaker.soundValue("SpeechEnhanceEnabled"), 0)
        XCTAssertEqual(speaker.soundValue("NightMode"), 0)
        XCTAssertNil(store.load())
    }

    func testDisablingProfilesRestoresImmediately() async {
        let enabled = settings(movie: speechMedium)
        let session = session(enabled)
        await session.playbackStarted(.movies).value
        var off = enabled
        off.activeProfiles.isEnabled = false
        await session.update(settings: off).value
        XCTAssertEqual(speaker.soundValue("NightMode"), 0)
    }

    func testFailedWriteLeavesNoClaim() async {
        speaker.failingWrites = ["NightMode"]
        let session = session(settings(movie: speechMedium))
        await session.playbackStarted(.movies).value
        XCTAssertNil(store.load()?.controls[.nightSound])
    }

    // MARK: Volume

    func testStartVolumeRaisesGraduallyUnderTheCapAndRestoresDownward() async {
        let session = session(settings(movie: SonosSoundProfile(isEnabled: true, startVolume: 30), maximum: 25))
        await session.playbackStarted(.movies).value
        XCTAssertEqual(speaker.volume, 25, "capped by the global maximum")
        let steps = transport.requests.filter { $0.soapAction.contains("SetRelativeVolume") }
            .compactMap { Int(FakeSpeaker.value("Adjustment", in: $0.body) ?? "") }
        XCTAssertTrue(steps.allSatisfy { $0 <= SonosSoundSession.rampStep })
        await session.playbackEnded().value
        XCTAssertEqual(speaker.volume, 12, "put back down")
    }

    func testVolumeIsNeverRaisedOnRestore() async {
        let session = session(settings(movie: SonosSoundProfile(isEnabled: true, startVolume: 8)))
        await session.playbackStarted(.movies).value
        XCTAssertEqual(speaker.volume, 8)
        await session.playbackEnded().value
        XCTAssertEqual(speaker.volume, 8, "Plozz never raises volume when content stops")
        XCTAssertNil(store.load())
    }

    func testVolumeTouchedByUserIsNotRestored() async {
        let session = session(settings(movie: SonosSoundProfile(isEnabled: true, startVolume: 20)))
        await session.playbackStarted(.movies).value
        speaker.volume = 17
        await session.playbackEnded().value
        XCTAssertEqual(speaker.volume, 17)
    }

    func testLimitBringsVolumeBackDownOnly() async {
        let session = session(settings(movie: SonosSoundProfile(isEnabled: true, volumeLimit: 15)))
        await session.playbackStarted(.movies).value
        XCTAssertEqual(speaker.volume, 12, "under the limit: untouched")
        speaker.volume = 22
        await session.enforceLimit(observedVolume: 22)?.value
        XCTAssertEqual(speaker.volume, 15)
        await session.playbackEnded().value
        speaker.volume = 30
        XCTAssertNil(session.enforceLimit(observedVolume: 30), "no limit when nothing is playing")
    }

    func testNightWindowStartingMidMovieReapplies() async {
        clock = Date(timeIntervalSince1970: 0) // midnight UTC; use local minutes below
        let nowMinute = SonosSoundSession.minuteOfDay(clock)
        let night = SonosNightProfile(profile: SonosSoundProfile(isEnabled: true, controls: [.nightSound: 1]),
                                      startMinute: (nowMinute + 10) % 1440, endMinute: (nowMinute + 120) % 1440)
        let session = session(settings(movie: SonosSoundProfile(isEnabled: true, controls: [.bass: 2]), night: night))
        await session.playbackStarted(.movies).value
        XCTAssertEqual(speaker.soundValue("NightMode"), 0)
        clock = clock.addingTimeInterval(15 * 60)
        await session.clockTick()?.value
        XCTAssertEqual(speaker.soundValue("NightMode"), 1)
        XCTAssertEqual(speaker.soundValue("Bass"), 2)
    }
}

final class SonosSpeakerArtworkTests: XCTestCase {
    func testModelsSeenOnTheOwnersNetwork() {
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Arc Ultra"), .arc)
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Era 300"), .era300)
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Sub 4"), .sub)
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Play:5"), .play5)
    }

    func testShapesThatDifferAreNotConfused() {
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Sub"), .sub)
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Sub Mini"), .subMini)
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Era 100"), .generic, "not drawn as an Era 300")
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Beam"), .generic, "not drawn as an Arc")
        XCTAssertEqual(SonosSpeakerArtwork(model: "Sonos Arc"), .arc)
    }
}

final class SonosPlaybackAudioTests: XCTestCase {
    private func record(_ controls: [SonosSoundControl: Int]) -> SonosSoundRestoreRecord {
        var record = SonosSoundRestoreRecord(speaker: arcUltra)
        for (control, applied) in controls { record.controls[control] = .init(original: 0, applied: applied) }
        return record
    }

    func testNothingStacksWithoutAProfileApplied() {
        let audio = SonosPlaybackAudio(playerDelaySeconds: 0.2, playerDialogueEnhancement: true)
        XCTAssertEqual(audio.stacking(with: nil), [])
        XCTAssertEqual(audio.stacking(with: record([.subLevel: 3])), [])
    }

    func testPlayerDelayStacksWithDialogSyncPlozzApplied() {
        let applied = record([.dialogSync: 2])
        XCTAssertEqual(SonosPlaybackAudio(playerDelaySeconds: -0.1).stacking(with: applied), [.delay])
        XCTAssertEqual(SonosPlaybackAudio(playerDelaySeconds: 0).stacking(with: applied), [])
        XCTAssertEqual(SonosPlaybackAudio(playerDelaySeconds: 0.1).stacking(with: record([.dialogSync: 0])), [],
                       "a profile that turns Dialog Sync off stacks nothing")
    }

    func testPlayerDialogueEnhancementStacksWithSpeechEnhancement() {
        let audio = SonosPlaybackAudio(playerDialogueEnhancement: true)
        XCTAssertEqual(audio.stacking(with: record([.speechEnhancement: 1])), [.dialogue])
        XCTAssertEqual(audio.stacking(with: record([.speechEnhancementBasic: 1])), [.dialogue])
        XCTAssertEqual(audio.stacking(with: record([.speechEnhancement: 0])), [])
        XCTAssertEqual(SonosPlaybackAudio().stacking(with: record([.speechEnhancement: 1])), [])
    }
}
