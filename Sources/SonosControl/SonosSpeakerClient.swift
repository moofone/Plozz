import Foundation

/// A single Sonos player Plozz has been told to control.
public struct SonosSpeaker: Codable, Equatable, Hashable, Sendable {
    /// Stable Sonos identity, e.g. `RINCON_C43875165D2D01400`. Addresses can
    /// change with DHCP; this does not.
    public var uuid: String
    public var host: String
    public var port: Int
    public var model: String
    public var roomName: String

    public init(uuid: String, host: String, port: Int = 1400, model: String, roomName: String) {
        self.uuid = uuid
        self.host = host
        self.port = port
        self.model = model
        self.roomName = roomName
    }
}

/// HTTP POST seam so the client can be tested without a speaker.
public protocol SonosHTTPTransport: Sendable {
    func post(url: URL, headers: [String: String], body: Data) async throws -> (status: Int, body: Data)
    func get(url: URL) async throws -> (status: Int, body: Data)
}

/// Talks to one Sonos speaker over its local UPnP control endpoints.
///
/// Safety contract (enforced here, not in the UI):
/// * only actions in `SonosAction` can be sent — no playback or transport;
/// * volume only moves in relative steps of at most `maximumStep`;
/// * a raise is clamped so the speaker never goes above `maximumVolume`.
public struct SonosSpeakerClient: Sendable {
    public static let maximumStep = 5

    public let speaker: SonosSpeaker
    private let transport: SonosHTTPTransport

    public init(speaker: SonosSpeaker, transport: SonosHTTPTransport = URLSessionSonosTransport()) {
        self.speaker = speaker
        self.transport = transport
    }

    // MARK: Reads

    public func volume() async throws -> Int {
        let fields = try await send(.getVolume, arguments: Self.masterChannel)
        return try Self.integer(fields, "CurrentVolume", in: 0...100)
    }

    public func isMuted() async throws -> Bool {
        let fields = try await send(.getMute, arguments: Self.masterChannel)
        return try Self.integer(fields, "CurrentMute", in: 0...1) == 1
    }

    public func inputFormat() async throws -> SonosInputFormat {
        let fields = try await send(.getZoneInfo, arguments: [])
        guard let raw = fields["HTAudioIn"] else { throw SonosError.missingField("HTAudioIn") }
        guard let code = Int(raw.trimmingCharacters(in: .whitespaces)), code >= 0 else {
            throw SonosError.valueOutOfRange("HTAudioIn")
        }
        return SonosInputFormat(code: code)
    }

    /// Reads one sound setting. Throws if the speaker doesn't support it.
    public func read(_ control: SonosSoundControl) async throws -> Int {
        switch control.wire {
        case let .eq(type):
            let fields = try await send(.getEQ, arguments: [("InstanceID", "0"), ("EQType", type)])
            return try Self.integer(fields, "CurrentValue", in: control.range)
        case .bass:
            return try Self.integer(try await send(.getBass, arguments: [("InstanceID", "0")]), "CurrentBass", in: control.range)
        case .treble:
            return try Self.integer(try await send(.getTreble, arguments: [("InstanceID", "0")]), "CurrentTreble", in: control.range)
        case .loudness:
            return try Self.integer(try await send(.getLoudness, arguments: Self.masterChannel), "CurrentLoudness", in: control.range)
        }
    }

    /// Reads every control and returns those this speaker actually has.
    /// Read-only.
    public func probeControls() async -> [SonosSoundControl: Int] {
        var found: [SonosSoundControl: Int] = [:]
        for control in SonosSoundControl.allCases where control.applies(toModel: speaker.model) {
            if let value = try? await read(control) { found[control] = value }
        }
        return found
    }

    // MARK: Writes

    /// Writes one sound setting; the value is range-checked before sending.
    public func write(_ control: SonosSoundControl, _ value: Int) async throws {
        guard control.range.contains(value) else { throw SonosError.valueOutOfRange(control.rawValue) }
        switch control.wire {
        case let .eq(type):
            _ = try await send(.setEQ, arguments: [("InstanceID", "0"), ("EQType", type), ("DesiredValue", String(value))])
        case .bass:
            _ = try await send(.setBass, arguments: [("InstanceID", "0"), ("DesiredBass", String(value))])
        case .treble:
            _ = try await send(.setTreble, arguments: [("InstanceID", "0"), ("DesiredTreble", String(value))])
        case .loudness:
            _ = try await send(.setLoudness, arguments: Self.masterChannel + [("DesiredLoudness", String(value))])
        }
    }

    /// Moves volume by a relative step (bounded to `maximumStep`) and returns
    /// the speaker-reported new volume. A raise reads first and is clamped so
    /// the result never exceeds `maximumVolume`; at or above it, nothing is sent.
    /// Lowering is always allowed.
    @discardableResult
    public func adjustVolume(by delta: Int, maximumVolume: Int) async throws -> Int {
        var step = min(max(delta, -Self.maximumStep), Self.maximumStep)
        if step > 0 {
            let current = try await volume()
            guard current < maximumVolume else { return current }
            step = min(step, maximumVolume - current)
        }
        guard step != 0 else { return try await volume() }
        let fields = try await send(.setRelativeVolume, arguments: Self.masterChannel + [("Adjustment", String(step))])
        return try Self.integer(fields, "NewVolume", in: 0...100)
    }

    public func setMuted(_ muted: Bool) async throws {
        _ = try await send(.setMute, arguments: Self.masterChannel + [("DesiredMute", muted ? "1" : "0")])
    }

    // MARK: Plumbing

    private static let masterChannel = [("InstanceID", "0"), ("Channel", "Master")]

    private func send(_ action: SonosAction, arguments: [(String, String)]) async throws -> [String: String] {
        guard let url = Self.controlURL(for: speaker, service: action.service) else {
            throw SonosError.invalidAddress
        }
        let headers = [
            "Content-Type": "text/xml; charset=\"utf-8\"",
            "SOAPAction": SonosSOAP.soapActionHeader(action),
        ]
        let (status, body) = try await transport.post(
            url: url, headers: headers, body: SonosSOAP.envelope(action, arguments: arguments)
        )
        guard status == 200 else { throw SonosError.httpStatus(status) }
        return try SonosSOAP.parseResponse(body, action: action)
    }

    static func controlURL(for speaker: SonosSpeaker, service: SonosService) -> URL? {
        guard (1...65535).contains(speaker.port), isPlainHost(speaker.host) else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = speaker.host
        components.port = speaker.port
        components.path = service.controlPath
        return components.url
    }

    /// Only a bare IPv4 address or hostname: no credentials, paths or ports.
    private static func isPlainHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        return host.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func integer(_ fields: [String: String], _ name: String, in range: ClosedRange<Int>) throws -> Int {
        guard let raw = fields[name] else { throw SonosError.missingField(name) }
        guard let value = Int(raw.trimmingCharacters(in: .whitespaces)), range.contains(value) else {
            throw SonosError.valueOutOfRange(name)
        }
        return value
    }
}

/// Production transport: short timeouts, no redirects, no proxies, no cache.
public final class URLSessionSonosTransport: NSObject, SonosHTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private let session: URLSession

    public init(timeout: TimeInterval = 4) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.connectionProxyDictionary = [:]
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
        super.init()
    }

    public func post(url: URL, headers: [String: String], body: Data) async throws -> (status: Int, body: Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        return try await perform(request)
    }

    public func get(url: URL) async throws -> (status: Int, body: Data) {
        try await perform(URLRequest(url: url))
    }

    private func perform(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        do {
            let (data, response) = try await session.data(for: request, delegate: self)
            guard data.count <= SonosSOAP.maximumResponseBytes else { throw SonosError.responseTooLarge }
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch let error as SonosError {
            throw error
        } catch {
            throw SonosError.transport(error.localizedDescription)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
