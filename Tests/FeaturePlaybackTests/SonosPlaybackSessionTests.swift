import CoreModels
import CoreNetworking
import XCTest

@testable import FeaturePlayback

private actor FakeSpeaker: SonosControlling {
    var live: SonosLiveState
    private(set) var writes: [SonosPlaybackChange] = []

    init(_ live: SonosLiveState) { self.live = live }

    func state(of player: SonosPlayer) async throws -> SonosLiveState { live }

    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {
        writes.append(SonosPlaybackChange(setting: setting, value: value))
        switch setting {
        case .volume: live.volume = value
        case .nightMode: live.nightMode = value == 1
        case .subLevel: live.subLevel = value
        default: break
        }
    }

    func setVolume(_ value: Int) { live.volume = value }
}

private func speaker(volume: Int = 12, night: Bool = false, sub: Int = 0) -> SonosLiveState {
    SonosLiveState(
        volume: volume, isMuted: false, nightMode: night, speechEnhancement: false,
        surroundLevel: 0, subLevel: sub, format: "Dolby Atmos"
    )
}

private let livingRoom = SonosPlayer(
    id: "RINCON_1", roomName: "Living Room", modelName: "Arc Ultra", host: "192.0.2.10:1400",
    isHomeTheater: true, groupMembers: []
)

private let nightProfile = [
    SonosPlaybackChange(setting: .nightMode, value: 1),
    SonosPlaybackChange(setting: .subLevel, value: -4),
    SonosPlaybackChange(setting: .volume, value: 20),
]

final class SonosBarScaleTests: XCTestCase {
    func testSpeakerCapScalesTheWholeSlider() {
        let scale = SonosBarScale(75)
        XCTAssertEqual(scale.position(100), 0.75)
        XCTAssertEqual(scale.position(50), 0.375)
        XCTAssertEqual(scale.position(0), 0)
        XCTAssertEqual(SonosBarScale(nil).position(100), 1)
        XCTAssertEqual(SonosBarScale(100).position(50), 0.5)
    }
}

final class SonosProfileLayerTests: XCTestCase {
    func testVolumeIsOnlyEverLowered() {
        var layer = SonosProfileLayer()
        XCTAssertTrue(layer.plan([SonosPlaybackChange(setting: .volume, value: 20)], state: speaker(volume: 12)).isEmpty)
        XCTAssertTrue(layer.isEmpty)
        let writes = layer.plan([SonosPlaybackChange(setting: .volume, value: 20)], state: speaker(volume: 35))
        XCTAssertEqual(writes, [SonosPlaybackChange(setting: .volume, value: 20)])
        XCTAssertEqual(layer.originals[.volume], 35)
    }

    func testUnchangedSettingsAreNotWrittenAndOriginalsAreKept() {
        var layer = SonosProfileLayer()
        let first = layer.plan(nightProfile, state: speaker(volume: 12, night: true, sub: 0))
        XCTAssertEqual(first.map(\.setting), [.subLevel])
        _ = layer.plan([SonosPlaybackChange(setting: .subLevel, value: -6)], state: speaker(sub: -4))
        XCTAssertEqual(layer.originals[.subLevel], 0, "the first original wins")
    }

    func testRestoreLeavesAVolumeTheUserMovedAlone() {
        var layer = SonosProfileLayer()
        _ = layer.plan(nightProfile, state: speaker(volume: 30))
        let untouched = layer.restorePlan(state: speaker(volume: 20))
        XCTAssertTrue(untouched.contains(SonosPlaybackChange(setting: .volume, value: 30)))
        let moved = layer.restorePlan(state: speaker(volume: 15))
        XCTAssertFalse(moved.contains { $0.setting == .volume })
        XCTAssertTrue(moved.contains(SonosPlaybackChange(setting: .nightMode, value: 0)))
    }
}

@MainActor
final class SonosPlaybackSessionTests: XCTestCase {
    private func session(_ fake: FakeSpeaker, showsVolume: Bool = true) -> SonosPlaybackSession {
        SonosPlaybackSession(
            player: livingRoom, controller: fake, nightChanges: nightProfile, nightEnds: "07:00",
            showsVolume: showsVolume, sleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
    }

    func testVolumeChangeShowsToastWithFormat() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.refresh(announce: true)
        XCTAssertNil(session.toast, "the first reading has nothing to compare with")
        await fake.setVolume(14)
        await session.refresh(announce: true)
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 14, isMuted: false, badges: [], nightLimit: nil, nightUntil: nil)
        )
    }

    func testAQuickVolumeReadShowsTheToastAndKeepsTheFormat() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.poll(announce: true)
        XCTAssertNil(session.toast, "the first poll reads the full state as the baseline")
        await fake.setVolume(11)
        await session.poll(announce: true)
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 11, isMuted: false, badges: [], nightLimit: nil, nightUntil: nil)
        )
    }

    func testAPushedVolumeChangeShowsTheToastAtOnce() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.refresh(announce: true)
        session.receive(SonosVolumeEvent(volume: 12))
        XCTAssertNil(session.toast, "an event with the same level is not a change")
        session.receive(SonosVolumeEvent(volume: 16))
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 16, isMuted: false, badges: [], nightLimit: nil, nightUntil: nil)
        )
    }

    func testTheToastNamesTheTitlesAudioNotTheSpeakersSignal() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        let stereo = TrackMenuBuilder.audioBadges(for: MediaTrack(id: 1, kind: .audio, displayTitle: "English", codec: "aac", channels: 2))
        XCTAssertEqual(stereo, [MediaBadge("AAC", style: .audio, detail: "2.0")])
        session.contentBadges = stereo
        await session.refresh(announce: true)
        session.receive(SonosVolumeEvent(volume: 13))
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 13, isMuted: false, badges: stereo,
                    nightLimit: nil, nightUntil: nil),
            "The speaker input must not override the stereo track")
        let surround = [MediaBadge("Dolby TrueHD", style: .dolby, detail: "7.1"), MediaBadge("Dolby Atmos", style: .dolby)]
        session.contentBadges = surround
        session.receive(SonosVolumeEvent(volume: 14))
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 14, isMuted: false, badges: surround,
                    nightLimit: nil, nightUntil: nil))
    }

    func testPlaybackInfoAndVolumeAgreeWhenSwitchingDTSProfiles() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.refresh(announce: true)
        let cases = [
            ("dca", "DTS-HD MA", 8, "DTS-HD MA", "7.1"),
            ("dts", "MA", 6, "DTS-HD MA", "5.1"),
            ("dca", "DTS-HD HRA", 6, "DTS-HD HRA", "5.1"),
            ("dts", "Main", 6, "DTS", "5.1")
        ]
        for (index, entry) in cases.enumerated() {
            let (codec, profile, channels, name, layout) = entry
            let track = MediaTrack(id: index, kind: .audio, displayTitle: "English", codec: codec,
                                   profile: profile, channels: channels)
            session.contentBadges = TrackMenuBuilder.audioBadges(for: track)
            session.receive(SonosVolumeEvent(volume: 13 + index))
            guard case let .volume(_, _, _, badges, _, _) = session.toast else { return XCTFail("no toast") }
            XCTAssertEqual(badges, [MediaBadge(name, style: .dts, detail: layout)])
            let info = PlaybackDiagnostics.base(
                from: .init(audio: .init(codec: codec, profile: profile, channels: channels)), mode: .plozzigen
            )
            XCTAssertEqual(info.audioCodecText, name)
            XCTAssertEqual(info.audioChannelsText, layout)
        }
    }

    func testOutsidePlaybackTheToastHasNoFormat() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.refresh(announce: true)
        session.receive(SonosVolumeEvent(volume: 13))
        guard case let .volume(_, _, _, badges, _, _)? = session.toast else { return XCTFail("no toast") }
        XCTAssertTrue(badges.isEmpty)
    }

    func testToastIsSilentWhenVolumeOnScreenIsOff() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake, showsVolume: false)
        await session.refresh(announce: true)
        await fake.setVolume(14)
        await session.refresh(announce: true)
        XCTAssertNil(session.toast)
    }

    func testNightOnWritesProfileAndOffRestoresIt() async {
        let fake = FakeSpeaker(speaker(volume: 30))
        let session = session(fake)
        await session.setNight(true)
        XCTAssertTrue(session.isNightOn)
        XCTAssertEqual(session.toast, .nightOn(until: "07:00", nightSound: true, subLevel: -4, volumeLimit: 20))
        var live = await fake.live
        XCTAssertEqual(live.volume, 20)
        XCTAssertEqual(live.nightMode, true)
        XCTAssertEqual(live.subLevel, -4)

        await session.setNight(false)
        XCTAssertFalse(session.isNightOn)
        live = await fake.live
        XCTAssertEqual(live.volume, 30)
        XCTAssertEqual(live.nightMode, false)
        XCTAssertEqual(live.subLevel, 0)
    }

    func testNightVolumeToastCarriesTheLimit() async {
        let fake = FakeSpeaker(speaker(volume: 30))
        let session = session(fake)
        await session.setNight(true)
        await fake.setVolume(18)
        await session.refresh(announce: true)
        guard case let .volume(_, level, _, _, limit, until)? = session.toast else {
            return XCTFail("expected a volume toast")
        }
        XCTAssertEqual(level, 18)
        XCTAssertEqual(limit, 20)
        XCTAssertEqual(until, "07:00")
    }

    func testFinishPutsTheSpeakerBack() async {
        let fake = FakeSpeaker(speaker(volume: 30))
        let session = session(fake)
        await session.apply(kind: .night, changes: nightProfile)
        await session.finish()
        let live = await fake.live
        XCTAssertEqual(live.volume, 30)
        XCTAssertFalse(session.isNightOn)
        XCTAssertNil(session.toast)
    }

    func testSignedFormatting() {
        XCTAssertEqual(SonosVolumeToast.signed(3), "+3")
        XCTAssertEqual(SonosVolumeToast.signed(-4), "\u{2212}4")
        XCTAssertEqual(SonosVolumeToast.signed(0), "0")
    }
}

private struct FixedProfiles: SonosSoundProfilesStoring {
    let profiles: SonosSoundProfiles
    func load() -> SonosSoundProfiles { profiles }
    func save(_ profiles: SonosSoundProfiles) {}
}

private struct FixedDiscovery: SonosDiscovering {
    let players: [SonosPlayer]
    func discover(timeout: Duration) async throws -> [SonosPlayer] { players }
}

@MainActor
final class SonosVolumeMonitorTests: XCTestCase {
    func testTheChosenRoomShowsItsVolumeAnywhereInTheApp() async throws {
        let fake = FakeSpeaker(speaker(volume: 12))
        var shown: SonosPlaybackSession?
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1")),
                discovery: FixedDiscovery(players: [livingRoom]), controller: fake,
                interval: .milliseconds(20)
            ) { shown = $0 }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(shown?.player.id, "RINCON_1")
        XCTAssertNil(shown?.toast, "no toast for the level the speaker already had")

        await fake.setVolume(15)
        try await Task.sleep(for: .milliseconds(150))
        if case let .volume(_, level, _, _, _, _)? = shown?.toast { XCTAssertEqual(level, 15) } else { XCTFail("no toast") }
    }

    func testAPlayerWithItsOwnSessionKeepsTheAppToastQuiet() async throws {
        let fake = FakeSpeaker(speaker(volume: 12))
        var shown: SonosPlaybackSession?
        SonosPlaybackActivity.runningSessions += 1
        defer { SonosPlaybackActivity.runningSessions -= 1 }
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1")),
                discovery: FixedDiscovery(players: [livingRoom]), controller: fake,
                interval: .milliseconds(20)
            ) { shown = $0 }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(150))
        await fake.setVolume(15)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNotNil(shown)
        XCTAssertNil(shown?.toast)
    }

    func testNoRoomChosenShowsNothing() async throws {
        var shown: SonosPlaybackSession?
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles()),
                discovery: FixedDiscovery(players: [livingRoom]), controller: FakeSpeaker(speaker())
            ) { shown = $0 }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(shown)
    }
}

private final class CountingDiscovery: SonosDiscovering, @unchecked Sendable {
    let players: [SonosPlayer]
    private(set) var searches = 0
    init(_ players: [SonosPlayer]) { self.players = players }
    func discover(timeout: Duration) async throws -> [SonosPlayer] {
        searches += 1
        return players
    }
}

@MainActor
final class SonosPlaybackLaunchTests: XCTestCase {
    override func setUp() { SonosKnownPlayers.forget() }
    override func tearDown() { SonosKnownPlayers.forget() }

    private func store(_ changes: [SonosProfileKind: [SonosProfileChange]]) -> FixedProfiles {
        FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1", changes: changes))
    }

    func testStartingAMovieWritesTheMoviesPreset() async throws {
        let fake = FakeSpeaker(speaker(volume: 30, sub: 0))
        let session = await SonosPlaybackStart.launch(
            kind: .movies,
            store: store([.movies: [SonosProfileChange(setting: .subLevel, value: -3)],
                          .tvShows: [SonosProfileChange(setting: .volumeLimit, value: 10)]]),
            discovery: CountingDiscovery([livingRoom]), controller: fake)
        XCTAssertNotNil(session)
        let writes = await fake.writes
        XCTAssertEqual(writes, [SonosPlaybackChange(setting: .subLevel, value: -3)], "only the movies preset, not TV shows'")
    }

    func testStartingAnEpisodeWritesTheTVShowsPreset() async throws {
        let fake = FakeSpeaker(speaker(volume: 30))
        _ = await SonosPlaybackStart.launch(
            kind: .tvShows,
            store: store([.movies: [SonosProfileChange(setting: .subLevel, value: -3)],
                          .tvShows: [SonosProfileChange(setting: .volumeLimit, value: 10)]]),
            discovery: CountingDiscovery([livingRoom]), controller: fake)
        let writes = await fake.writes
        XCTAssertEqual(writes, [SonosPlaybackChange(setting: .volume, value: 10)])
    }

    func testAKnownSpeakerIsNotSearchedForAgain() async throws {
        let discovery = CountingDiscovery([livingRoom])
        let fake = FakeSpeaker(speaker())
        let presets = store([.movies: [SonosProfileChange(setting: .subLevel, value: -3)]])
        _ = await SonosPlaybackStart.launch(kind: .movies, store: presets, discovery: discovery, controller: fake)
        _ = await SonosPlaybackStart.launch(kind: .movies, store: presets, discovery: discovery, controller: fake)
        XCTAssertEqual(discovery.searches, 1, "the second title reuses the speaker found for the first")
    }
}
