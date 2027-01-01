import XCTest
@testable import CoreModels

@MainActor
final class AIEndpointModelTests: XCTestCase {
    private final class Keychain: SecureStoring, @unchecked Sendable {
        var values: [String: String] = [:]
        var fails = false
        func setString(_ value: String, for key: String) throws { if fails { throw CocoaError(.fileWriteUnknown) }; values[key] = value }
        func string(for key: String) -> String? { values[key] }
        func readString(for key: String) throws -> String? { values[key] }
        func removeValue(for key: String) throws { if fails { throw CocoaError(.fileWriteUnknown) }; values[key] = nil }
    }

    private let keychain = Keychain()

    private func model(_ result: AIEndpointCheck = .working) -> AIEndpointModel {
        AIEndpointModel(store: AIEndpointStore(secureStore: keychain)) { _ in result }
    }

    func testAddresses() {
        for (typed, expected) in [
            ("https://api.openai.com/v1", "https://api.openai.com/v1"), ("api.openai.com", "https://api.openai.com/v1"),
            (" https://api.openai.com/v1/chat/completions ", "https://api.openai.com/v1"), ("192.168.1.5:8080", "http://192.168.1.5:8080/v1"),
            ("media-server", "http://media-server/v1"), ("Studio.local/api/", "http://studio.local/api"),
            ("https://example.com/openai/v1/", "https://example.com/openai/v1"), ("http://example.com:11434", "http://example.com:11434/v1")
        ] {
            XCTAssertEqual(AIEndpoint.baseURL(from: typed)?.absoluteString, expected, typed)
        }
        for typed in ["", "not an address", "ftp://example.com", "https://me:secret@example.com/v1", "https://example.com/v1?key=1"] {
            XCTAssertNil(AIEndpoint.baseURL(from: typed), typed)
        }
    }

    func testStartsWithOpenAIAndNeedsAModel() {
        let model = model()
        XCTAssertEqual(model.address, "https://api.openai.com/v1")
        XCTAssertNil(model.saved)
        XCTAssertFalse(model.canSave)
        model.model = "a-model"
        XCTAssertTrue(model.canSave)
    }

    func testSavesTogetherAndNeverShowsTheKey() {
        let first = model()
        (first.address, first.key, first.model) = ("192.168.1.5:8080", " secret ", "a-model")
        first.save()
        XCTAssertEqual(first.key, "")
        XCTAssertFalse(first.canSave, "Nothing left to save")
        let again = model()
        XCTAssertEqual(again.saved, .init(baseURL: URL(string: "http://192.168.1.5:8080/v1")!, key: "secret", model: "a-model"))
        XCTAssertEqual(again.key, "")
        XCTAssertEqual(again.address, "http://192.168.1.5:8080/v1")
        again.remove()
        XCTAssertTrue(keychain.values.isEmpty)
        XCTAssertEqual(again.address, "https://api.openai.com/v1")
    }

    func testASavedKeyStaysWithItsServer() {
        let model = model()
        (model.address, model.key, model.model) = ("https://api.openai.com/v1", "secret", "a-model")
        model.save()
        model.model = "another"
        XCTAssertEqual(model.draft?.key, "secret")
        for address in ["https://example.com/v1", "http://api.openai.com/v1", "https://api.openai.com:8443/v1"] {
            model.address = address
            XCTAssertNil(model.draft?.key, address)
            XCTAssertFalse(model.keepsSavedKey, address)
        }
    }

    func testATestResultIsClearedByAnEditAndKeptBySaving() async {
        let model = model(.keyRejected)
        model.model = "a-model"
        await model.test()
        XCTAssertEqual(model.status, .checked(.keyRejected))
        model.key = "k"
        XCTAssertEqual(model.status, .idle)
        await model.test()
        model.save()
        XCTAssertEqual(model.status, .checked(.keyRejected))
    }

    func testAFailedSaveIsReported() {
        let model = model()
        model.model = "a-model"
        keychain.fails = true
        model.save()
        XCTAssertEqual(model.status, .storageFailed)
        XCTAssertNil(model.saved)
        XCTAssertEqual(model.model, "a-model")
    }
}
