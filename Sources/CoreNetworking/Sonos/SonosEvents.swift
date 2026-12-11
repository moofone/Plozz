import Foundation
#if canImport(Network)
import Network
#endif

/// A volume event from the speaker. Either part can be missing: an event carries only what changed.
public struct SonosVolumeEvent: Sendable, Equatable {
    public var volume: Int?
    public var isMuted: Bool?

    public init(volume: Int? = nil, isMuted: Bool? = nil) {
        self.volume = volume
        self.isMuted = isMuted
    }
}

/// Pure parsing for UPnP RenderingControl event bodies.
public enum SonosEventParser {
    /// The Master volume and mute in a NOTIFY body, whose `LastChange` holds an escaped XML event.
    public static func volumeEvent(fromNotify body: String) -> SonosVolumeEvent? {
        let text = body
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
        let volume = masterValue(of: "Volume", in: text).flatMap(Int.init)
        let mute = masterValue(of: "Mute", in: text).map { $0 == "1" }
        guard volume != nil || mute != nil else { return nil }
        return SonosVolumeEvent(volume: volume, isMuted: mute)
    }

    private static func masterValue(of element: String, in text: String) -> String? {
        let pattern = "<\(element)\\s+channel=\"Master\"\\s+val=\"([0-9]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// Seconds from a `TIMEOUT: Second-600` header.
    public static func timeoutSeconds(_ header: String?) -> Int? {
        guard let header, let value = header.split(separator: "-").last.flatMap({ Int($0) }) else { return nil }
        return value
    }

    /// `Content-Length` of an HTTP request head, and where its body starts. nil until the head is complete.
    static func head(of data: Data) -> (bodyStart: Int, contentLength: Int)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var length = 0
        for line in head.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                length = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        return (end.upperBound - data.startIndex, length)
    }
}

#if canImport(Network)
/// Subscribes to a speaker's RenderingControl events and calls `onEvent` the moment its volume or mute changes, instead of
/// waiting for the next poll. A small HTTP listener on this device receives the speaker's NOTIFY requests.
public final class SonosVolumeEvents: @unchecked Sendable {
    private let queue = DispatchQueue(label: "plozz.sonos.events")
    private let session: URLSession
    private var listener: NWListener?
    private var sid: String?
    private var host: String?
    private var renewTask: Task<Void, Never>?
    private let onEvent: @Sendable (SonosVolumeEvent) -> Void

    public init(session: URLSession = .shared, onEvent: @escaping @Sendable (SonosVolumeEvent) -> Void) {
        self.session = session
        self.onEvent = onEvent
    }

    deinit { renewTask?.cancel(); listener?.cancel() }

    /// Starts the listener and subscribes. Throws when either fails; the caller keeps polling then.
    public func start(host: String) async throws {
        let port = try await listen()
        guard let callbackAddress = Self.localAddress(reaching: host) else { throw SonosError.badResponse }
        let callback = "http://\(callbackAddress):\(port)/sonos"
        let timeout = try await subscribe(host: host, callback: callback)
        queue.sync { self.host = host }
        renewTask = Task { [weak self] in
            var seconds = max(60, timeout - 60)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, !Task.isCancelled else { return }
                if let renewed = try? await self.renew(host: host) {
                    seconds = max(60, renewed - 60)
                } else if let fresh = try? await self.subscribe(host: host, callback: callback) {
                    seconds = max(60, fresh - 60)
                } else {
                    seconds = 30
                }
            }
        }
    }

    public func stop() {
        renewTask?.cancel()
        renewTask = nil
        let (sid, host) = queue.sync { (self.sid, self.host) }
        listener?.cancel()
        listener = nil
        guard let sid, let host, let url = Self.eventURL(host: host) else { return }
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.httpMethod = "UNSUBSCRIBE"
        request.setValue(sid, forHTTPHeaderField: "SID")
        session.dataTask(with: request).resume()
    }

    // MARK: Subscription

    private static func eventURL(host: String) -> URL? {
        URL(string: "http://\(host)/MediaRenderer/RenderingControl/Event")
    }

    private func subscribe(host: String, callback: String) async throws -> Int {
        guard let url = Self.eventURL(host: host) else { throw SonosError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "SUBSCRIBE"
        request.setValue("<\(callback)>", forHTTPHeaderField: "CALLBACK")
        request.setValue("upnp:event", forHTTPHeaderField: "NT")
        request.setValue("Second-600", forHTTPHeaderField: "TIMEOUT")
        return try await send(request)
    }

    private func renew(host: String) async throws -> Int {
        guard let url = Self.eventURL(host: host), let sid = queue.sync(execute: { self.sid }) else {
            throw SonosError.badResponse
        }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "SUBSCRIBE"
        request.setValue(sid, forHTTPHeaderField: "SID")
        request.setValue("Second-600", forHTTPHeaderField: "TIMEOUT")
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> Int {
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let sid = http.value(forHTTPHeaderField: "SID") else { throw SonosError.badResponse }
        queue.sync { self.sid = sid }
        return SonosEventParser.timeoutSeconds(http.value(forHTTPHeaderField: "TIMEOUT")) ?? 600
    }

    // MARK: Listener

    /// A fixed port first (one listener per speaker in practice), so the callback is easy to check on the network.
    static let preferredPort: UInt16 = 3401

    private func listen() async throws -> UInt16 {
        if let port = try? await listen(on: NWEndpoint.Port(rawValue: Self.preferredPort) ?? .any) { return port }
        return try await listen(on: .any)
    }

    private func listen(on port: NWEndpoint.Port) async throws -> UInt16 {
        let listener = try NWListener(using: .tcp, on: port)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    resumed = true
                    listener.cancel()
                    continuation.resume(throwing: error)
                case .cancelled:
                    resumed = true
                    continuation.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let head = SonosEventParser.head(of: buffer), buffer.count >= head.bodyStart + head.contentLength {
                let body = String(decoding: buffer.dropFirst(head.bodyStart).prefix(head.contentLength), as: UTF8.self)
                let reply = Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
                if let event = SonosEventParser.volumeEvent(fromNotify: body) { self.onEvent(event) }
            } else if isComplete || error != nil || buffer.count > 256 * 1024 {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    // MARK: Address

    /// This device's IPv4 address on the speaker's network.
    static func localAddress(reaching host: String) -> String? {
        let ip = host.split(separator: ":").first.map(String.init) ?? host
        var target = in_addr()
        guard inet_pton(AF_INET, ip, &target) == 1 else { return nil }
        let speaker = UInt32(bigEndian: target.s_addr)
        let interfaces = LocalSubnetScanner.localIPv4Interfaces()
        let match = interfaces.first { ($0.address & $0.netmask) == (speaker & $0.netmask) } ?? interfaces.first
        return match.map { LocalSubnetScanner.dottedDecimal($0.address) }
    }
}
#endif
