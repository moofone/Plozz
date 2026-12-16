import CoreModels
import CoreNetworking
import CryptoKit
import FeatureLiveTVCore
import Foundation
import ProviderIPTV
@testable import TestSupportPerformance
import XCTest

@MainActor
final class IPTVPublicPlaylistTests: XCTestCase {
    func testFrozenPublicPlaylistsPreserveEveryRecordAndMetadataField() throws {
        for (source, data) in try frozenSources() {
            let parser = M3UPlaylistParser(permitsAuthenticationHeaders: true)
            check(try parser.parse(data), against: source)
            check(try parser.parse(String(decoding: data, as: UTF8.self)), against: source)
            for chunkSize in [1, 7, 4_096, 65_536] {
                var stream = parser.makeCatalogStream()
                var entries: [M3UPlaylistParser.CatalogEntry] = []
                for start in stride(from: 0, to: data.count, by: chunkSize) {
                    try stream.append(data.subdata(in: start..<min(start + chunkSize, data.count)))
                    entries += stream.takeCatalogEntries()
                    XCTAssertLessThanOrEqual(stream.bufferedByteCount, M3UPlaylistParser.maximumLineBytes + 3)
                }
                let result = try stream.finish()
                entries += stream.takeCatalogEntries()
                XCTAssertEqual(stream.byteCount, data.count, source.name)
                XCTAssertEqual(result.entryCount, source.entries, source.name)
                XCTAssertEqual(result.skippedEntryCount, 0, source.name)
                XCTAssertEqual(result.declaredGuideURLs.map(\.absoluteString), source.guides, source.name)
                XCTAssertTrue(result.channels.isEmpty, "Catalogue mode must not retain a second complete catalogue")
                XCTAssertEqual(entries.count, source.channels.count, source.name)
                for (entry, expected) in zip(entries, source.channels) {
                    check(entry.channel, against: expected, source: source.name)
                    XCTAssertEqual(entry.attributes, expected.attributes, source.name)
                    XCTAssertNil(entry.duration, source.name)
                    XCTAssertTrue(entry.hasExplicitName, source.name)
                }
            }
        }
    }

    func testFrozenPublicPlaylistsAcceptBOMAndLineEndingVariants() throws {
        for (source, data) in try frozenSources() {
            let text = String(decoding: data, as: UTF8.self)
            for separator in ["\r\n", "\r", "\u{0085}", "\u{2028}", "\u{2029}"] {
                let variant = "\u{FEFF}" + text.trimmingCharacters(in: .newlines)
                    .replacingOccurrences(of: "\n", with: separator)
                check(try M3UPlaylistParser().parse(Data(variant.utf8)), against: source)
            }
        }
    }

    func testFrozenPublicPlaylistsReachTheGuideWithoutCreatingVideoLibraries() async throws {
        for (source, data) in try frozenSources() {
            try await check(Source(
                name: source.name, url: "https://fixture.invalid/" + source.file,
                file: source.file, entries: source.entries, httpEntries: source.entries,
                bytes: source.bytes, sha256: source.sha256, error: nil
            ), data: data, expectedNames: Set(source.channels.map(\.name)))
        }
    }

    func testPerformanceFrozenPublicPlaylistParsing() async throws {
        try PerformanceProbe.requireEnabled()
        let sources = try frozenSources()
        let chunks = sources.map { _, data in
            stride(from: 0, to: data.count, by: 16_384).map {
                data.subdata(in: $0..<min($0 + 16_384, data.count))
            }
        }
        for catalog in [false, true] {
            try await PerformanceProbe.measure(self, scenario: catalog ? "m3u-public-catalog" : "m3u-public-data") {
                var records = 0
                var bytes = 0
                for _ in 0..<10 {
                    for (index, pair) in sources.enumerated() {
                        let (source, data) = pair
                        let parser = M3UPlaylistParser(permitsAuthenticationHeaders: true)
                        let result: M3UPlaylistImport
                        var count = 0
                        var lastID: String?
                        if catalog {
                            var stream = parser.makeCatalogStream()
                            for chunk in chunks[index] {
                                try stream.append(chunk)
                                let entries = stream.takeCatalogEntries()
                                count += entries.count
                                lastID = entries.last?.channel.id ?? lastID
                            }
                            result = try stream.finish()
                            let entries = stream.takeCatalogEntries()
                            count += entries.count
                            lastID = entries.last?.channel.id ?? lastID
                        } else {
                            result = try parser.parse(data)
                            count = result.channels.count
                            lastID = result.channels.last?.id
                        }
                        XCTAssertEqual(result.entryCount, source.entries)
                        XCTAssertEqual(result.skippedEntryCount, 0)
                        XCTAssertEqual(count, source.entries)
                        XCTAssertEqual(lastID, source.channels.last?.id)
                        records += count
                        bytes += data.count
                    }
                }
                XCTAssertEqual(records, 21_900)
                return ["records": records, "bytes": bytes, "playlists": 50]
            }
        }
    }

    private func frozenSources() throws -> [(FrozenSource, Data)] {
        let directory = try XCTUnwrap(Bundle.module.resourceURL)
            .appendingPathComponent("Fixtures/PublicPlaylists")
        let manifest = try JSONDecoder().decode(
            FrozenManifest.self, from: Data(contentsOf: directory.appendingPathComponent("expected.json"))
        )
        XCTAssertEqual(manifest.sources.map(\.name), [
            "plutotv_us", "plex_us", "samsungtvplus_us", "roku_all", "tubi_all"
        ])
        XCTAssertEqual(manifest.sources.map(\.entries), [464, 705, 590, 255, 176])
        return try manifest.sources.map { source in
            let data = try Data(contentsOf: directory.appendingPathComponent(source.file))
            XCTAssertEqual(data.count, source.bytes, source.name)
            XCTAssertEqual(DigestHex.encode(SHA256.hash(data: data)), source.sha256, source.name)
            XCTAssertEqual(source.channels.count, source.entries, source.name)
            return (source, data)
        }
    }

    private func check(_ result: M3UPlaylistImport, against source: FrozenSource) {
        XCTAssertEqual(result.entryCount, source.entries, source.name)
        XCTAssertEqual(result.skippedEntryCount, 0, source.name)
        XCTAssertEqual(result.declaredGuideURLs.map(\.absoluteString), source.guides, source.name)
        XCTAssertEqual(result.channels.count, source.channels.count, source.name)
        for (channel, expected) in zip(result.channels, source.channels) {
            check(channel, against: expected, source: source.name)
        }
    }

    private func check(_ channel: M3UPlaylistChannel, against expected: ExpectedChannel, source: String) {
        XCTAssertEqual(channel.id, expected.id, source)
        XCTAssertEqual(channel.name, expected.name, source)
        XCTAssertEqual(channel.number, expected.number, source)
        XCTAssertEqual(channel.streamURL?.absoluteString, expected.streamURL, source)
        XCTAssertEqual(channel.logoURL?.absoluteString, expected.logoURL, source)
        XCTAssertEqual(channel.guideID, expected.guideID, source)
        XCTAssertEqual(channel.guideName, expected.guideName, source)
        XCTAssertEqual(channel.groups, expected.groups, source)
        XCTAssertEqual(channel.category, expected.groups.first ?? "Other", source)
        XCTAssertEqual(channel.tagline, expected.groups.isEmpty ? "Other" : expected.groups.joined(separator: " • "), source)
        XCTAssertNil(channel.language, source)
        XCTAssertNil(channel.country, source)
        XCTAssertNil(channel.replayTemplate, source)
        XCTAssertTrue(channel.httpHeaders.isEmpty, source)
    }

    private struct FrozenManifest: Decodable { let sources: [FrozenSource] }
    private struct FrozenSource: Decodable {
        let name: String
        let file: String
        let entries: Int
        let bytes: Int
        let sha256: String
        let guides: [String]
        let channels: [ExpectedChannel]
    }
    private struct ExpectedChannel: Decodable {
        let id: String
        let name: String
        let number: Int
        let streamURL: String
        let logoURL: String?
        let guideID: String?
        let guideName: String?
        let groups: [String]
        let attributes: [String: String]
    }

    func testCapturedPublicPlaylistsReachTheGuideWithoutCreatingVideoLibraries() async throws {
        let corpus = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/iptv-playlist-corpus")
        let manifestURL = corpus.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw XCTSkip("Opt in with python3 tools/iptv-playlist-corpus.py; no network is used by this test")
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        XCTAssertFalse(manifest.sources.isEmpty)
        for source in manifest.sources {
            if let error = source.error {
                XCTFail("Public corpus download failed for \(source.name): \(error)")
                continue
            }
            let data = try Data(contentsOf: corpus.appendingPathComponent(source.file))
            XCTAssertEqual(data.count, source.bytes, source.name)
            XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), source.sha256)
            try await check(source, data: data)
        }
    }

    private func check(_ source: Source, data: Data, expectedNames: Set<String>? = nil) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            IPTVFixture.state.reset()
            try? FileManager.default.removeItem(at: root)
        }
        let origin = try XCTUnwrap(URL(string: source.url))
        var parser = M3UPlaylistParser(baseURL: origin, permitsAuthenticationHeaders: true).makeCatalogStream()
        try parser.append(data)
        _ = try parser.finish()
        let entries = parser.takeCatalogEntries()
        XCTAssertEqual(entries.count, source.httpEntries, "\(source.name): unsupported lines must not become channels")
        let expectedNames = expectedNames ?? Set(entries.map(\.channel.name))
        XCTAssertFalse(expectedNames.isEmpty, source.name)
        // A fork may warm guide metadata during enrollment. Keep that request
        // hermetic instead of following a capture's declared production guide.
        IPTVFixture.state.handler = { request in
            if request.url?.path == "/corpus-guide.xml" {
                return (200, ["Content-Type": "application/xml"], Data("<tv/>".utf8))
            }
            return (200, [:], data)
        }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/" + source.file)),
            guideURL: XCTUnwrap(URL(string: "https://provider.test/corpus-guide.xml"))
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: source.name, deviceID: "corpus",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: source.name, credentialRevision: .init(),
                           localMediaContext: .init(accountID: source.name, profileID: "corpus", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        do {
            let libraries = try await provider.libraries()
            XCTAssertTrue(libraries.isEmpty, "\(source.name) invented VOD libraries: \(libraries.map(\.id))")
            let channels = try await provider.liveTVChannels()
            XCTAssertEqual(Set(channels.map(\.name)), expectedNames, source.name)
            let context = LiveTVAuthorizedServerProvider(
                accountID: source.name, authorizationID: "corpus", kind: .iptv, provider: provider
            )
            var configuration = LiveTVSourcesConfiguration()
            let enrollment = LiveTVServerEnrollmentCoordinator()
            let added = await enrollment.refresh(
                choices: [.init(id: source.name, name: source.name, userName: "IPTV", kind: .iptv)],
                resolver: { $0 == source.name ? context : nil },
                configuration: { configuration }, suppressedAccountIDs: { [] },
                apply: { configuration = $0 }
            )
            XCTAssertEqual(added.count, 1, source.name)
            let imports = LiveTVPrototypeImportModel(
                configuration: configuration, serverProviderResolver: { $0 == source.name ? context : nil }
            )
            let model = LiveTVPrototypeModel(channels: [])
            await imports.reload(into: model)
            XCTAssertEqual(imports.catalogPhase, .loaded, source.name)
            XCTAssertNil(imports.serverSources.first?.failure, source.name)
            XCTAssertEqual(model.visibleChannels.count, channels.count, source.name)
            XCTAssertEqual(imports.serverChannelReferences.count, channels.count, source.name)
            print("IPTV_CORPUS name=\(source.name) input=\(try XCTUnwrap(source.entries)) parsed=\(entries.count) channels=\(channels.count) libraries=\(libraries.count)")
        } catch {
            await provider.teardown()
            throw error
        }
        await provider.teardown()
    }

    private struct Manifest: Decodable { let sources: [Source] }
    private struct Source: Decodable {
        let name: String
        let url: String
        let file: String
        let entries: Int?
        let httpEntries: Int?
        let bytes: Int?
        let sha256: String?
        let error: String?
    }
}
