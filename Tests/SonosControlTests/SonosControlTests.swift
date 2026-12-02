import Foundation
@testable import SonosControl
import XCTest

/// Records every request and answers from a script; never touches a network.
final class FakeSonosTransport: SonosHTTPTransport, @unchecked Sendable {
    struct Request {
        let url: URL
        let soapAction: String
        let body: String
    }

    private let lock = NSLock()
    private var _requests: [Request] = []
    private let respond: @Sendable (Request) throws -> (Int, String)

    init(respond: @escaping @Sendable (Request) throws -> (Int, String)) {
        self.respond = respond
    }

    var requests: [Request] { lock.withLock { _requests } }
    var actions: [String] {
        requests.map { String($0.soapAction.split(separator: "#").last ?? "").replacingOccurrences(of: "\"", with: "") }
    }

    func post(url: URL, headers: [String: String], body: Data) async throws -> (status: Int, body: Data) {
        let request = Request(url: url, soapAction: headers["SOAPAction"] ?? "",
                              body: String(decoding: body, as: UTF8.self))
        lock.withLock { _requests.append(request) }
        let (status, text) = try respond(request)
        return (status, Data(text.utf8))
    }

    func get(url: URL) async throws -> (status: Int, body: Data) {
        let request = Request(url: url, soapAction: "GET", body: "")
        lock.withLock { _requests.append(request) }
        let (status, text) = try respond(request)
        return (status, Data(text.utf8))
    }
}

/// A scripted speaker: holds volume/mute and answers like Sonos firmware.
final class FakeSpeaker: @unchecked Sendable {
    private let lock = NSLock()
    var volume: Int
    var muted = false
    var inputCode = 63
    var isUnreachable = false
    /// Sound settings by wire name (EQ types plus "Bass", "Treble", "Loudness").
    /// Missing names answer like unsupported hardware (HTTP 500).
    var sound: [String: Int] = [:]
    /// Wire names whose writes fail.
    var failingWrites: Set<String> = []

    init(volume: Int) { self.volume = volume }

    static let arcUltraSound: [String: Int] = [
        "SpeechEnhanceEnabled": 0, "DialogLevel": 1, "NightMode": 0, "SurroundEnable": 1,
        "SurroundLevel": 0, "MusicSurroundLevel": 0, "SurroundMode": 1, "HeightChannelLevel": 2,
        "SubEnable": 1, "SubGain": 2, "AudioDelay": 0, "Bass": 0, "Treble": 0, "Loudness": 1,
    ]

    func soundValue(_ name: String) -> Int? { lock.withLock { sound[name] } }
    func setSound(_ name: String, _ value: Int) { lock.withLock { sound[name] = value } }

    func respond(_ request: FakeSonosTransport.Request) -> (Int, String) {
        lock.withLock {
            if isUnreachable { return (503, "") }
            let action = request.soapAction.split(separator: "#").last.map { String($0.dropLast()) } ?? ""
            switch action {
            case "GetVolume":
                return (200, Self.envelope(action, "<CurrentVolume>\(volume)</CurrentVolume>"))
            case "GetMute":
                return (200, Self.envelope(action, "<CurrentMute>\(muted ? 1 : 0)</CurrentMute>"))
            case "GetZoneInfo":
                return (200, Self.envelope(action, "<SerialNumber>x</SerialNumber><HTAudioIn>\(inputCode)</HTAudioIn>"))
            case "SetRelativeVolume":
                let adjustment = Int(Self.value("Adjustment", in: request.body) ?? "0") ?? 0
                volume = min(max(volume + adjustment, 0), 100)
                return (200, Self.envelope(action, "<NewVolume>\(volume)</NewVolume>"))
            case "SetMute":
                muted = Self.value("DesiredMute", in: request.body) == "1"
                return (200, Self.envelope(action, ""))
            case "GetEQ":
                guard let type = Self.value("EQType", in: request.body), let value = sound[type] else { return (500, "") }
                return (200, Self.envelope(action, "<CurrentValue>\(value)</CurrentValue>"))
            case "SetEQ":
                guard let type = Self.value("EQType", in: request.body), sound[type] != nil,
                      !failingWrites.contains(type),
                      let value = Int(Self.value("DesiredValue", in: request.body) ?? "") else { return (500, "") }
                sound[type] = value
                return (200, Self.envelope(action, ""))
            case "GetBass", "GetTreble", "GetLoudness":
                let name = String(action.dropFirst(3))
                guard let value = sound[name] else { return (500, "") }
                return (200, Self.envelope(action, "<Current\(name)>\(value)</Current\(name)>"))
            case "SetBass", "SetTreble", "SetLoudness":
                let name = String(action.dropFirst(3))
                guard sound[name] != nil, !failingWrites.contains(name),
                      let value = Int(Self.value("Desired\(name)", in: request.body) ?? "") else { return (500, "") }
                sound[name] = value
                return (200, Self.envelope(action, ""))
            default:
                return (500, "")
            }
        }
    }

    static func envelope(_ action: String, _ fields: String) -> String {
        """
        <?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>\
        <u:\(action)Response xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">\(fields)\
        </u:\(action)Response></s:Body></s:Envelope>
        """
    }

    static func value(_ name: String, in body: String) -> String? {
        guard let start = body.range(of: "<\(name)>"), let end = body.range(of: "</\(name)>") else { return nil }
        return String(body[start.upperBound..<end.lowerBound])
    }
}

private enum Fixture {
    static let arcUltra = SonosSpeaker(uuid: "RINCON_TEST01400", host: "192.0.2.10",
                                       model: "Sonos Arc Ultra", roomName: "Living Room")
    static let otherSpeaker = SonosSpeaker(uuid: "RINCON_OTHER01400", host: "192.0.2.11",
                                           model: "Sonos Era 300", roomName: "Office")
    static let maximumVolume = 40

    static func client(_ speaker: FakeSpeaker) -> (SonosSpeakerClient, FakeSonosTransport) {
        let transport = FakeSonosTransport { speaker.respond($0) }
        return (SonosSpeakerClient(speaker: arcUltra, transport: transport), transport)
    }
}

final class SonosSOAPTests: XCTestCase {
    func testEnvelopeTargetsRenderingControlMasterChannel() throws {
        let speaker = FakeSpeaker(volume: 10)
        let (client, transport) = Fixture.client(speaker)
        let volume = try awaitResult { try await client.volume() }
        XCTAssertEqual(volume, 10)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url.absoluteString, "http://192.0.2.10:1400/MediaRenderer/RenderingControl/Control")
        XCTAssertEqual(request.soapAction, "\"urn:schemas-upnp-org:service:RenderingControl:1#GetVolume\"")
        XCTAssertTrue(request.body.contains("<InstanceID>0</InstanceID><Channel>Master</Channel>"))
    }

    func testZoneInfoUsesDevicePropertiesEndpoint() throws {
        let speaker = FakeSpeaker(volume: 10)
        let (client, transport) = Fixture.client(speaker)
        let format = try awaitResult { try await client.inputFormat() }
        XCTAssertEqual(format.label, "Dolby Atmos (MAT 2.0)")
        XCTAssertEqual(transport.requests.first?.url.path, "/DeviceProperties/Control")
    }

    func testRejectsDoctypeAndEntities() {
        let hostile = """
        <?xml version="1.0"?><!DOCTYPE x [<!ENTITY a "aaaa">]><GetVolumeResponse><CurrentVolume>&a;</CurrentVolume></GetVolumeResponse>
        """
        XCTAssertThrowsError(try SonosSOAP.parseResponse(Data(hostile.utf8), action: .getVolume)) {
            XCTAssertEqual($0 as? SonosError, .unsafeXML)
        }
    }

    func testRejectsOversizedResponse() {
        let huge = Data(repeating: 0x20, count: SonosSOAP.maximumResponseBytes + 1)
        XCTAssertThrowsError(try SonosSOAP.parseResponse(huge, action: .getVolume)) {
            XCTAssertEqual($0 as? SonosError, .responseTooLarge)
        }
    }

    func testRejectsMalformedAndMissingResponseElement() {
        XCTAssertThrowsError(try SonosSOAP.parseResponse(Data("<a><b>".utf8), action: .getVolume))
        let wrong = FakeSpeaker.envelope("GetMute", "<CurrentMute>0</CurrentMute>")
        XCTAssertThrowsError(try SonosSOAP.parseResponse(Data(wrong.utf8), action: .getVolume)) {
            XCTAssertEqual($0 as? SonosError, .malformedResponse)
        }
    }

    func testOutOfRangeVolumeIsAnErrorNotAValue() {
        let transport = FakeSonosTransport { _ in
            (200, FakeSpeaker.envelope("GetVolume", "<CurrentVolume>250</CurrentVolume>"))
        }
        let client = SonosSpeakerClient(speaker: Fixture.arcUltra, transport: transport)
        XCTAssertThrowsError(try awaitResult { try await client.volume() }) {
            XCTAssertEqual($0 as? SonosError, .valueOutOfRange("CurrentVolume"))
        }
    }

    func testHTTPErrorSurfaces() {
        let transport = FakeSonosTransport { _ in (500, "") }
        let client = SonosSpeakerClient(speaker: Fixture.arcUltra, transport: transport)
        XCTAssertThrowsError(try awaitResult { try await client.volume() }) {
            XCTAssertEqual($0 as? SonosError, .httpStatus(500))
        }
    }

    func testRejectsHostsThatCouldRedirectTheRequest() {
        for host in ["", "192.0.2.10/evil", "user@192.0.2.10", "192.0.2.10:80", "a b"] {
            let speaker = SonosSpeaker(uuid: "x", host: host, model: "m", roomName: "r")
            XCTAssertNil(SonosSpeakerClient.controlURL(for: speaker, service: .renderingControl), host)
        }
    }

    func testActionAllowlistHasNoPlaybackOrAbsoluteVolume() {
        let names = Set(SonosAction.allCases.map(\.rawValue))
        XCTAssertEqual(names, [
            "GetVolume", "GetMute", "SetRelativeVolume", "SetMute", "GetZoneInfo",
            "GetEQ", "SetEQ", "GetBass", "SetBass", "GetTreble", "SetTreble", "GetLoudness", "SetLoudness",
        ])
        XCTAssertFalse(names.contains("SetVolume"))
        XCTAssertTrue(names.isDisjoint(with: ["Play", "Pause", "Stop", "Seek", "Next", "SetAVTransportURI"]))
    }
}

final class SonosVolumeSafetyTests: XCTestCase {
    func testRaiseIsClampedToMaximumVolume() throws {
        let speaker = FakeSpeaker(volume: 38)
        let (client, transport) = Fixture.client(speaker)
        let result = try awaitResult { try await client.adjustVolume(by: 5, maximumVolume: Fixture.maximumVolume) }
        XCTAssertEqual(result, 40)
        XCTAssertEqual(speaker.volume, 40)
        XCTAssertTrue(transport.requests.last?.body.contains("<Adjustment>2</Adjustment>") == true)
    }

    func testRaiseAtOrAboveMaximumSendsNoWrite() throws {
        let speaker = FakeSpeaker(volume: 55)
        let (client, transport) = Fixture.client(speaker)
        let result = try awaitResult { try await client.adjustVolume(by: 1, maximumVolume: Fixture.maximumVolume) }
        XCTAssertEqual(result, 55)
        XCTAssertEqual(transport.actions, ["GetVolume"])
    }

    func testLoweringIsAlwaysAllowedAndStepIsBounded() throws {
        let speaker = FakeSpeaker(volume: 55)
        let (client, transport) = Fixture.client(speaker)
        let result = try awaitResult { try await client.adjustVolume(by: -50, maximumVolume: Fixture.maximumVolume) }
        XCTAssertEqual(result, 50)
        XCTAssertEqual(transport.actions, ["SetRelativeVolume"])
        XCTAssertTrue(transport.requests[0].body.contains("<Adjustment>-5</Adjustment>"))
    }

    func testRaiseStepIsBounded() throws {
        let speaker = FakeSpeaker(volume: 10)
        let (client, _) = Fixture.client(speaker)
        let result = try awaitResult { try await client.adjustVolume(by: 99, maximumVolume: 100) }
        XCTAssertEqual(result, 15)
    }
}

@MainActor
final class SonosVolumeControllerTests: XCTestCase {
    private func controller(_ speaker: FakeSpeaker, settings: SonosVolumeSettings) -> (SonosVolumeController, FakeSonosTransport) {
        let transport = FakeSonosTransport { speaker.respond($0) }
        let controller = SonosVolumeController(
            settings: settings,
            makeClient: { SonosSpeakerClient(speaker: $0, transport: transport) },
            now: { Date(timeIntervalSince1970: 1) }
        )
        return (controller, transport)
    }

    private var enabled: SonosVolumeSettings {
        SonosVolumeSettings(isEnabled: true, speaker: Fixture.arcUltra, maximumVolume: Fixture.maximumVolume)
    }

    func testDisabledControllerSendsNothing() async {
        let speaker = FakeSpeaker(volume: 10)
        let (controller, transport) = controller(speaker, settings: SonosVolumeSettings(speaker: Fixture.arcUltra))
        await controller.refresh()
        await controller.adjustVolume(by: 1)
        await controller.toggleMute()
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertFalse(controller.isActive)
    }

    func testRefreshReadsVolumeMuteAndFormat() async {
        let speaker = FakeSpeaker(volume: 10)
        speaker.inputCode = 84_934_658
        let (controller, transport) = controller(speaker, settings: enabled)
        await controller.refresh()
        XCTAssertEqual(controller.state.volume, 10)
        XCTAssertEqual(controller.state.isMuted, false)
        XCTAssertEqual(controller.state.inputFormat?.label, "Multichannel PCM 5.1")
        XCTAssertTrue(controller.state.isReachable)
        XCTAssertEqual(Set(transport.actions), ["GetVolume", "GetMute", "GetZoneInfo"])
    }

    func testFailureKeepsLastValueButMarksStale() async {
        let speaker = FakeSpeaker(volume: 10)
        let (controller, _) = controller(speaker, settings: enabled)
        await controller.refresh()
        speaker.isUnreachable = true
        await controller.refresh()
        XCTAssertEqual(controller.state.volume, 10, "Last confirmed value stays visible")
        XCTAssertFalse(controller.state.isReachable, "…but is shown as stale")
        XCTAssertEqual(controller.state.lastError, .httpStatus(503))
    }

    func testNeverReachedSpeakerHasNoVolume() async {
        let speaker = FakeSpeaker(volume: 10)
        speaker.isUnreachable = true
        let (controller, _) = controller(speaker, settings: enabled)
        await controller.refresh()
        XCTAssertNil(controller.state.volume, "Never invent a volume (e.g. 0)")
    }

    func testAdjustConfirmsSpeakerReportedVolume() async {
        let speaker = FakeSpeaker(volume: 10)
        let (controller, _) = controller(speaker, settings: enabled)
        await controller.adjustVolume(by: -1)
        XCTAssertEqual(controller.state.volume, 9)
        XCTAssertEqual(controller.changeCount, 1)
    }

    func testToggleMuteReadsBackConfirmedState() async {
        let speaker = FakeSpeaker(volume: 10)
        let (controller, transport) = controller(speaker, settings: enabled)
        await controller.refresh()
        await controller.toggleMute()
        XCTAssertEqual(controller.state.isMuted, true)
        XCTAssertEqual(Array(transport.actions.suffix(2)), ["SetMute", "GetMute"])
    }

    func testMuteToggleRequiresKnownState() async {
        let speaker = FakeSpeaker(volume: 10)
        let (controller, transport) = controller(speaker, settings: enabled)
        await controller.toggleMute()
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testChangingSpeakerClearsState() async {
        let speaker = FakeSpeaker(volume: 10)
        let (controller, _) = controller(speaker, settings: enabled)
        await controller.refresh()
        var other = enabled
        other.speaker = Fixture.otherSpeaker
        controller.update(settings: other)
        XCTAssertNil(controller.state.volume)
        XCTAssertNil(controller.state.inputFormat)
    }
}

final class SonosSettingsAndFormatTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "SonosSettings-\(UUID())"
        return UserDefaults(suiteName: name)!
    }

    func testDefaultsToOff() {
        let settings = SonosVolumeSettingsStore(defaults: defaults()).load()
        XCTAssertFalse(settings.isEnabled)
        XCTAssertNil(settings.activeSpeaker)
        XCTAssertEqual(settings.maximumVolume, SonosVolumeSettings.defaultMaximumVolume)
    }

    func testEnabledWithoutSpeakerIsInactive() {
        XCTAssertNil(SonosVolumeSettings(isEnabled: true).activeSpeaker)
    }

    func testNightSoundIsReportedOnlyForASpeakerInUseThatHasIt() {
        XCTAssertTrue(SonosVolumeSettings(isEnabled: true, speaker: Fixture.arcUltra).speakerHasNightSound)
        // Chosen but switched off: Plozz is not using the speaker.
        XCTAssertFalse(SonosVolumeSettings(isEnabled: false, speaker: Fixture.arcUltra).speakerHasNightSound)
        XCTAssertFalse(SonosVolumeSettings(isEnabled: true).speakerHasNightSound)
        // An Era 300 on its own has no Night Sound.
        XCTAssertFalse(SonosVolumeSettings(isEnabled: true, speaker: Fixture.otherSpeaker).speakerHasNightSound)
    }

    func testRoundTripsAndClampsMaximum() {
        let store = SonosVolumeSettingsStore(defaults: defaults())
        store.save(SonosVolumeSettings(isEnabled: true, speaker: Fixture.arcUltra, maximumVolume: 400))
        let loaded = store.load()
        XCTAssertEqual(loaded.activeSpeaker, Fixture.arcUltra)
        XCTAssertEqual(loaded.maximumVolume, 100)
    }

    func testCorruptStorageFallsBackToOff() {
        let store = defaults()
        store.set(Data("nope".utf8), forKey: SonosVolumeSettingsStore.storageKey)
        XCTAssertEqual(SonosVolumeSettingsStore(defaults: store).load(), .disabled)
    }

    func testInputFormatsObservedOnArcUltra() {
        // 21 was read from the owner's Arc Ultra with the TV idle.
        XCTAssertEqual(SonosInputFormat(code: 21).kind, .noInput)
        XCTAssertFalse(SonosInputFormat(code: 21).hasSignal)
        XCTAssertTrue(SonosInputFormat(code: 63).isAtmos)
        XCTAssertEqual(SonosInputFormat(code: 118_489_090).label, "Multichannel PCM 7.1")
        XCTAssertEqual(SonosInputFormat(code: 999).kind, .unknown)
        XCTAssertEqual(SonosInputFormat(code: 999).label, "Unknown format (999)")
    }
}

/// Runs an async throwing body from a synchronous XCTest assertion.
private func awaitResult<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
        done.signal()
    }
    guard done.wait(timeout: .now() + 5) == .success, let result = box.result else {
        throw SonosError.transport("timed out")
    }
    return try result.get()
}

private final class ResultBox<T: Sendable>: @unchecked Sendable {
    var result: Result<T, Error>?
}

final class SonosDiscoveryParsingTests: XCTestCase {
    // Trimmed from the owner's Arc Ultra (`_sonos._tcp` TXT and description).
    private let txt = [
        "uuid": "RINCON_C43875165D2D01400",
        "location": "http://192.168.2.149:1400/xml/device_description.xml",
        "hhid": "Sonos_x",
    ]

    private func description(udn: String = "uuid:RINCON_C43875165D2D01400",
                             model: String = "Sonos Arc Ultra") -> Data {
        Data("""
        <?xml version="1.0" encoding="utf-8" ?><root xmlns="urn:schemas-upnp-org:device-1-0">\
        <device><manufacturer>Sonos, Inc.</manufacturer><modelName>\(model)</modelName>\
        <UDN>\(udn)</UDN><roomName>Living Room</roomName><displayName>Arc Ultra</displayName>\
        <deviceList><device><modelName>Nested</modelName><roomName>Wrong</roomName></device></deviceList>\
        </device></root>
        """.utf8)
    }

    func testParsesArcUltraAdvertisement() throws {
        let record = try XCTUnwrap(SonosAdvertisement.record(txt: txt))
        let found = try SonosAdvertisement.speaker(description: description(), record: record)
        XCTAssertEqual(found.speaker, SonosSpeaker(uuid: "RINCON_C43875165D2D01400", host: "192.168.2.149",
                                                   model: "Sonos Arc Ultra", roomName: "Living Room"))
        XCTAssertEqual(found.displayName, "Arc Ultra")
        XCTAssertTrue(found.isHomeTheater)
        XCTAssertFalse(found.isSubwoofer)
    }

    func testRejectsLocationsOutsideTheSpeakerDescription() {
        for location in ["https://192.168.2.149:1400/xml/device_description.xml",
                         "http://192.168.2.149:80/xml/device_description.xml",
                         "http://user@192.168.2.149:1400/xml/device_description.xml",
                         "http://192.168.2.149:1400/other"] {
            var bad = txt
            bad["location"] = location
            XCTAssertNil(SonosAdvertisement.record(txt: bad), location)
        }
        var badUUID = txt
        badUUID["uuid"] = "RINCON_<x>"
        XCTAssertNil(SonosAdvertisement.record(txt: badUUID))
    }

    func testDescriptionMustMatchAdvertisedSpeaker() throws {
        let record = try XCTUnwrap(SonosAdvertisement.record(txt: txt))
        XCTAssertThrowsError(try SonosAdvertisement.speaker(description: description(udn: "uuid:RINCON_OTHER"), record: record))
    }

    func testSubwooferIsIdentified() throws {
        let record = try XCTUnwrap(SonosAdvertisement.record(txt: txt))
        let found = try SonosAdvertisement.speaker(description: description(model: "Sonos Sub 4"), record: record)
        XCTAssertTrue(found.isSubwoofer)
    }
}

@MainActor
final class SonosVolumeServiceTests: XCTestCase {
    private func service(_ speaker: FakeSpeaker, discovered: [SonosDiscoveredSpeaker] = [])
        -> (SonosVolumeService, FakeSonosTransport) {
        let transport = FakeSonosTransport { speaker.respond($0) }
        let defaults = UserDefaults(suiteName: "SonosService-\(UUID())")!
        let store = SonosVolumeSettingsStore(defaults: defaults)
        store.save(SonosVolumeSettings(isEnabled: true, speaker: Fixture.arcUltra))
        let service = SonosVolumeService(
            store: store,
            restoreStore: SonosSoundRestoreStore(defaults: defaults),
            makeClient: { SonosSpeakerClient(speaker: $0, transport: transport) },
            discover: { discovered },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        return (service, transport)
    }

    func testPlaybackAudioIsShownAndClearedWhenPlaybackEnds() async {
        let (service, _) = service(FakeSpeaker(volume: 10))
        service.playbackAudioChanged(SonosPlaybackAudio(delivery: .unchanged, playerDelaySeconds: 0.2))
        XCTAssertEqual(service.playbackAudio?.delivery, .unchanged)
        XCTAssertEqual(service.stacking, [], "no profile applied anything, so nothing stacks")
        XCTAssertNil(service.announcement)
        service.playbackEnded()
        XCTAssertNil(service.playbackAudio)
    }

    func testFirstReadDoesNotAnnounce() async {
        let speaker = FakeSpeaker(volume: 10)
        let (service, _) = service(speaker)
        await service.poll()
        XCTAssertNil(service.announcement)
        XCTAssertEqual(service.controller.state.volume, 10)
    }

    func testExternalVolumeChangeAnnounces() async {
        let speaker = FakeSpeaker(volume: 10)
        let (service, _) = service(speaker)
        await service.poll()
        speaker.volume = 12
        await service.poll()
        XCTAssertEqual(service.announcement?.reason, .volume)
        XCTAssertEqual(service.controller.state.volume, 12)
    }

    func testFormatChangeAnnounces() async {
        let speaker = FakeSpeaker(volume: 10)
        speaker.inputCode = 21
        let (service, _) = service(speaker)
        await service.poll()
        speaker.inputCode = 63
        await service.poll()
        XCTAssertEqual(service.announcement?.reason, .format)
    }

    func testPollingSendsReadsOnly() async {
        let speaker = FakeSpeaker(volume: 10)
        let (service, transport) = service(speaker)
        for _ in 0..<3 { await service.poll() }
        XCTAssertEqual(Set(transport.actions), ["GetVolume", "GetMute", "GetZoneInfo"])
        XCTAssertEqual(speaker.volume, 10)
    }

    func testRediscoversMovedSpeakerByUUID() async {
        let speaker = FakeSpeaker(volume: 10)
        speaker.isUnreachable = true
        var moved = Fixture.arcUltra
        moved.host = "192.0.2.99"
        let (service, _) = service(speaker, discovered: [SonosDiscoveredSpeaker(speaker: moved, displayName: "Arc Ultra")])
        for _ in 0..<SonosVolumeService.failuresBeforeRediscovery { await service.poll() }
        XCTAssertEqual(service.settings.speaker?.host, "192.0.2.99")
    }

    func testNothingRunsWhileDisabled() async {
        let speaker = FakeSpeaker(volume: 10)
        let (service, transport) = service(speaker)
        var off = service.settings
        off.isEnabled = false
        service.update(off)
        service.setAppActive(true)
        await service.poll()
        XCTAssertTrue(transport.requests.isEmpty)
    }
}
