import Foundation
import Observation

/// A server that speaks the OpenAI Chat Completions API: OpenAI's own, or any other the
/// user runs or pays for.
public struct AIEndpoint: Codable, Equatable, Sendable {
    /// The API's root, as OpenAI's own libraries take it: `https://api.openai.com/v1`.
    public var baseURL: URL
    /// Local servers often need none.
    public var key: String?
    public var model: String

    public init(baseURL: URL, key: String? = nil, model: String) {
        self.baseURL = baseURL
        self.key = key
        self.model = model
    }

    public static let openAIAddress = "https://api.openai.com/v1"

    /// Accepts a bare host ("192.168.1.5:8080" gets `/v1`), or the full address of the chat
    /// request. `nil` when it can't be an address, or carries a login or query.
    public static func baseURL(from typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let hasScheme = text.contains("://")
        guard var parts = URLComponents(string: hasScheme ? text : "https://" + text),
              let host = parts.host?.lowercased(), !host.isEmpty, let scheme = parts.scheme?.lowercased(),
              ["http", "https"].contains(scheme), parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        // Home servers seldom have a certificate. Anything with a public name gets https.
        parts.scheme = hasScheme ? scheme : parts.port != nil || isLocal(host) ? "http" : "https"
        parts.host = host
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/chat/completions") { path.removeLast("/chat/completions".count) }
        parts.path = path.isEmpty ? "/v1" : path
        return parts.url
    }

    private static func isLocal(_ host: String) -> Bool {
        !host.contains(".") || host.hasSuffix(".local") || host.allSatisfy { $0.isNumber || $0 == "." }
    }

    /// A key belongs to the server it was entered for.
    func isSameServer(as url: URL) -> Bool {
        baseURL.scheme == url.scheme && baseURL.host == url.host && baseURL.port == url.port
    }
}

/// What a test message to an ``AIEndpoint`` showed.
public enum AIEndpointCheck: Equatable, Sendable {
    case working
    case keyRejected
    case unknownModel
    /// Something answered, but not the way OpenAI's API does.
    case notCompatible
    /// Out of credit, or asked too often.
    case limitReached
    case unreachable
}

public protocol AIEndpointStoring: Sendable {
    func load() -> AIEndpoint?
    func save(_ endpoint: AIEndpoint) throws
    func remove() throws
}

/// Kept whole in the Keychain, so a key can't end up beside another server's address.
public struct AIEndpointStore: AIEndpointStoring {
    static let account = "com.plozz.ai.endpoint"
    private let secureStore: SecureStoring

    public init(secureStore: SecureStoring) {
        self.secureStore = secureStore
    }

    public func load() -> AIEndpoint? {
        secureStore.string(for: Self.account).flatMap { try? JSONDecoder().decode(AIEndpoint.self, from: Data($0.utf8)) }
    }

    public func save(_ endpoint: AIEndpoint) throws {
        try secureStore.setString(String(decoding: JSONEncoder().encode(endpoint), as: UTF8.self), for: Self.account)
    }

    public func remove() throws {
        try secureStore.removeValue(for: Self.account)
    }
}

/// The Settings form for the household's ``AIEndpoint``.
@MainActor
@Observable
public final class AIEndpointModel {
    public enum Status: Equatable, Sendable {
        case idle, checking, checked(AIEndpointCheck), storageFailed
    }

    public var address: String { didSet { changed(from: oldValue, to: address) } }
    /// Never filled in from the saved key.
    public var key = "" { didSet { changed(from: oldValue, to: key) } }
    public var model: String { didSet { changed(from: oldValue, to: model) } }
    public private(set) var saved: AIEndpoint?
    public private(set) var status: Status = .idle

    private let store: AIEndpointStoring
    private let check: @Sendable (AIEndpoint) async -> AIEndpointCheck

    public init(store: AIEndpointStoring, check: @escaping @Sendable (AIEndpoint) async -> AIEndpointCheck) {
        self.store = store
        self.check = check
        let endpoint = store.load()
        saved = endpoint
        address = endpoint?.baseURL.absoluteString ?? AIEndpoint.openAIAddress
        model = endpoint?.model ?? ""
    }

    /// What the form describes, once it is complete.
    public var draft: AIEndpoint? {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = AIEndpoint.baseURL(from: address), !model.isEmpty else { return nil }
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(baseURL: url, key: typed.isEmpty ? keptKey(for: url) : typed, model: model)
    }

    /// Whether leaving the key blank keeps the saved one.
    public var keepsSavedKey: Bool {
        AIEndpoint.baseURL(from: address).flatMap(keptKey) != nil
    }

    public var canSave: Bool { draft != nil && draft != saved }

    private func keptKey(for url: URL) -> String? {
        saved.flatMap { $0.isSameServer(as: url) ? $0.key : nil }
    }

    public func save() {
        guard let draft else { return }
        do {
            try store.save(draft)
            show(draft)
        } catch { status = .storageFailed }
    }

    public func remove() {
        do {
            try store.remove()
            show(nil)
        } catch { status = .storageFailed }
    }

    public func test() async {
        guard let endpoint = draft else { return }
        status = .checking
        let result = await check(endpoint)
        // An answer about something since edited says nothing about what is on screen.
        if status == .checking, endpoint == draft { status = Task.isCancelled ? .idle : .checked(result) }
    }

    private func show(_ endpoint: AIEndpoint?) {
        let tested = endpoint != nil && endpoint == draft ? status : .idle
        saved = endpoint
        address = endpoint?.baseURL.absoluteString ?? AIEndpoint.openAIAddress
        key = ""
        model = endpoint?.model ?? ""
        status = tested == .storageFailed ? .idle : tested
    }

    private func changed(from old: String, to new: String) {
        if old != new { status = .idle }
    }
}
