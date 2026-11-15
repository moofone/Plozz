import XCTest
@testable import FeatureLiveTVCore

final class LiveTVChannelLogoLibraryTests: XCTestCase {
    private func compressed(_ text: String) throws -> Data {
        try (Data(text.utf8) as NSData).compressed(using: .zlib) as Data
    }

    func testSharedLibraryResolvesFromTheBundledIndex() async {
        let library = LiveTVChannelLogoLibrary.shared
        let byID = await library.logoURL(guideID: "TSN1.ca", name: "anything")
        XCTAssertEqual(byID?.scheme, "https")
        let byName = await library.logoURL(guideID: nil, name: "UK| BBC ONE ᴴᴰ")
        XCTAssertEqual(byName?.scheme, "https")
        let unknown = await library.logoURL(guideID: nil, name: "- NO EVENT STREAMING - | CA: SOCCER PPV 142")
        XCTAssertNil(unknown)
    }

    func testRowsDecodeAndMalformedRowsAreSkipped() throws {
        let rows = [
            "TSN1.ca\tCA\tTSN 1\tTSN\u{1F}The Sports Network\thttps://logos.example/tsn1.png",
            "NoLogo.ca\tCA\tNo Logo\t\t",
            "Insecure.ca\tCA\tInsecure\t\thttp://logos.example/a.png",
            "\tCA\tNo ID\t\thttps://logos.example/b.png",
            "Short.ca\tCA\tShort",
            "Plain.us\tUS\tPlain\t\thttps://logos.example/plain.png"
        ].joined(separator: "\n")
        let entries = LiveTVChannelLogoLibrary.entries(from: try compressed(rows))
        XCTAssertEqual(entries.map(\.id), ["TSN1.ca", "Plain.us"])
        XCTAssertEqual(entries.first?.alternateNames, ["TSN", "The Sports Network"])
        XCTAssertEqual(entries.first?.country, "ca")
        XCTAssertEqual(entries.first?.logoURL?.absoluteString, "https://logos.example/tsn1.png")
    }

    func testUnreadableOrMissingIndexMatchesNothing() async {
        XCTAssertEqual(LiveTVChannelLogoLibrary.entries(from: Data([1, 2, 3, 4])), [])
        XCTAssertEqual(LiveTVChannelLogoLibrary.entries(from: Data()), [])
        let missing = LiveTVChannelLogoLibrary { nil }
        let url = await missing.logoURL(guideID: "TSN1.ca", name: "TSN 1")
        XCTAssertNil(url)
    }

    func testIndexIsReadOnceForConcurrentLookups() async throws {
        let reads = Counter()
        let data = try compressed("TSN1.ca\tCA\tTSN 1\t\thttps://logos.example/tsn1.png")
        let library = LiveTVChannelLogoLibrary {
            reads.increment()
            return data
        }
        await withTaskGroup(of: URL?.self) { group in
            for _ in 0..<20 { group.addTask { await library.logoURL(guideID: nil, name: "CA: TSN 1 HD") } }
            for await url in group { XCTAssertEqual(url?.absoluteString, "https://logos.example/tsn1.png") }
        }
        XCTAssertEqual(reads.value, 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
