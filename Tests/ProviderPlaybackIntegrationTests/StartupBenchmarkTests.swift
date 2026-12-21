import AVFoundation
import XCTest
@preconcurrency import AetherEngine
@testable import EnginePlozzigen
@testable import AppRuntime
import CoreModels
import CoreNetworking
import FeaturePlayback
import ProviderJellyfin

/// Local measurement scaffolding: time a direct-play start per engine option set.
/// Plays muted, never reports playback, so no resume point or watched state changes.
@MainActor
final class StartupBenchmarkTests: XCTestCase {
    struct Config: Decodable {
        struct Item: Decodable { let id: String; let start: Double; let label: String }
        let baseURL: URL
        let serverID: String
        let userID: String
        let tokenFile: String
        let items: [Item]
        let variants: [String]
        let repeats: Int
        let output: String
    }

    static func apply(_ variant: String, to options: inout LoadOptions) {
        for part in variant.split(separator: "+") {
            switch part {
            case "base": break
            case "exact": options.resumeSnapBackSeconds = nil
            case "prompt": options.vodStartsPromptly = true
            case "seg2": options.vodSegmentDuration = 2
            case "seg1": options.vodSegmentDuration = 1
            case "tail1m": options.sourceTailPrefetchBytes = 1 << 20
            case "head4": options.boundsResumedHeadFetch = true
            case "noattach": options.readsContainerAttachmentsAtOpen = false
            default: XCTFail("unknown variant part \(part)")
            }
        }
    }

    func testStartupBenchmark() async throws {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_STARTUP_BENCH_CONFIG"] else {
            throw XCTSkip("Local startup benchmark only.")
        }
        let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let token = try String(contentsOfFile: config.tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let session = UserSession(
            server: .init(id: config.serverID, name: "Bench", baseURL: config.baseURL, provider: .jellyfin),
            userID: config.userID, userName: "Bench",
            deviceID: "plozz-startup-bench", accessToken: token
        )
        let revision = CredentialRevision()
        // The tvOS app links Plozzigen, so it advertises hybrid direct play.
        let provider = JellyfinProvider(session: session, accountID: "bench", credentialRevision: revision,
                                        http: PlaybackTestHTTPClient(), hybridEngineEnabled: true)
        let resolver = ManagedAuthenticatedHTTPResolver()
        resolver.configure { _ in
            .init(provider: .jellyfin, accountID: "bench", credentialRevision: revision,
                  baseURL: provider.authenticatedHTTPOrigin,
                  token: token, resourceResolver: nil)
        }
        var lines: [String] = []
        for round in 0..<config.repeats {
            for variant in config.variants {
                for item in config.items {
                    let row = try await run(item: item, variant: variant, provider: provider, resolver: resolver)
                    var record = row
                    record["round"] = round
                    let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
                    let line = String(decoding: data, as: UTF8.self)
                    lines.append(line)
                    print("BENCH \(line)")
                    try (lines.joined(separator: "\n") + "\n").write(toFile: config.output, atomically: true, encoding: .utf8)
                    try await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    /// Host Wi-Fi receive counter; the simulator shares the host network stack.
    static func receivedBytes() -> UInt64 {
        var total: UInt64 = 0
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return 0 }
        defer { freeifaddrs(list) }
        var cursor = list
        while let entry = cursor?.pointee {
            if String(cString: entry.ifa_name) == "en0", entry.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
               let data = entry.ifa_data?.assumingMemoryBound(to: if_data.self) {
                total += UInt64(data.pointee.ifi_ibytes)
            }
            cursor = entry.ifa_next
        }
        return total
    }

    private func run(
        item: Config.Item, variant: String, provider: JellyfinProvider, resolver: ManagedAuthenticatedHTTPResolver
    ) async throws -> [String: Any] {
        let wallStart = Date().timeIntervalSince1970
        let started = ContinuousClock.now
        var options = StreamingPlaybackOptions(quality: .original)
        options.startPosition = item.start
        let request = try await provider.playbackInfo(
            for: item.id, mediaSourceID: nil, forceTranscode: false, streaming: options
        )
        let infoDone = started.duration(to: .now)
        let delivery = request.isTranscoding ? "transcode" : (request.isManifestStream ? "manifest" : "direct")
        PlozzigenVideoEngine.benchmarkLoadOptions = { Self.apply(variant, to: &$0) }
        defer { PlozzigenVideoEngine.benchmarkLoadOptions = nil }
        let engine = try PlozzigenVideoEngine(authenticatedHTTPResolver: resolver)
        let rx0 = Self.receivedBytes()
        var rxAtFrame: UInt64?
        let loadStart = ContinuousClock.now
        let load = Task { await engine.load(request: request, startPosition: item.start) }
        let output = AVPlayerItemVideoOutput(outputSettings: nil)
        var attachedItem: AVPlayerItem?
        var players = Set<ObjectIdentifier>()
        var firstFrame: Duration?
        var presented: Duration?
        var playing: Duration?
        var loadReturned: Duration?
        var landedAt: Double?
        var failure: String?
        let deadline = ContinuousClock.now + .seconds(45)
        while ContinuousClock.now < deadline {
            if loadReturned == nil, load.isCancelled == false, engine.status != .loading, engine.status != .idle {
                loadReturned = loadStart.duration(to: .now)
            }
            if case .failed(let error) = engine.status { failure = "\(error)"; break }
            engine.benchmarkMute()
            if let player = engine.nowPlayingPlayer {
                players.insert(ObjectIdentifier(player))
                if !player.isMuted { player.isMuted = true }
                if let current = player.currentItem, current !== attachedItem {
                    current.add(output)
                    attachedItem = current
                }
                if firstFrame == nil, let current = attachedItem, current.status == .readyToPlay,
                   output.hasNewPixelBuffer(forItemTime: current.currentTime())
                    || output.copyPixelBuffer(forItemTime: current.currentTime(), itemTimeForDisplay: nil) != nil {
                    firstFrame = loadStart.duration(to: .now)
                    rxAtFrame = Self.receivedBytes()
                }
                if playing == nil, player.timeControlStatus == .playing, let landedAt,
                   engine.currentTime > landedAt + 0.25 {
                    playing = loadStart.duration(to: .now)
                }
            }
            if presented == nil, engine.hasPresentedVideoFrame {
                presented = loadStart.duration(to: .now)
                landedAt = engine.currentTime
            }
            // The software path has no AVPlayer; count it playing once the clock moves past the start.
            if playing == nil, engine.nowPlayingPlayer == nil, let landedAt, !engine.isPaused,
               engine.currentTime > landedAt + 0.25 {
                playing = loadStart.duration(to: .now)
            }
            if playing != nil, firstFrame != nil || engine.nowPlayingPlayer == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let ms: (Duration?) -> Any = { $0.map { Int(($0.components.seconds * 1000) + $0.components.attoseconds / 1_000_000_000_000_000) } ?? NSNull() }
        let row: [String: Any] = [
            "item": item.label, "variant": variant, "delivery": delivery, "start": item.start, "wallStart": wallStart,
            "wallLoad": wallStart + Double(ms(infoDone) as? Int ?? 0) / 1000,
            "infoMs": ms(infoDone), "firstFrameMs": ms(firstFrame), "presentedMs": ms(presented),
            "playingMs": ms(playing), "statusMs": ms(loadReturned), "players": players.count,
            "route": players.isEmpty ? "software" : "native",
            "position": engine.currentTime, "landedAt": landedAt ?? NSNull(), "failure": failure ?? NSNull(),
            "mbToFirstFrame": rxAtFrame.map { Double($0 &- rx0) / 1e6 } ?? NSNull(),
            "mbToDeadlineOrPlay": Double(Self.receivedBytes() &- rx0) / 1e6
        ]
        engine.stop()
        load.cancel()
        _ = await load.value
        return row
    }
}
