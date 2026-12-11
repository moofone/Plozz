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
            .volume(room: "Living Room", level: 14, isMuted: false, format: "Dolby Atmos", nightLimit: nil, nightUntil: nil)
        )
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
