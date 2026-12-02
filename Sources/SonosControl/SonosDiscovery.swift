import Foundation
import Network

/// One Sonos player as advertised on the local network.
public struct SonosDiscoveredSpeaker: Equatable, Hashable, Identifiable, Sendable {
    public var speaker: SonosSpeaker
    /// Sonos's own short product name, e.g. "Arc Ultra".
    public var displayName: String
    public var id: String { speaker.uuid }

    /// Subwoofers have no volume of their own; the picker hides them.
    public var isSubwoofer: Bool { speaker.model.localizedCaseInsensitiveContains("Sub") }

    public var artwork: SonosSpeakerArtwork { SonosSpeakerArtwork(model: speaker.model) }

    /// Products that take TV audio over HDMI: the natural choice for an Apple TV.
    public var isHomeTheater: Bool {
        ["Arc", "Beam", "Ray", "Amp"].contains { speaker.model.localizedCaseInsensitiveContains($0) }
    }
}

/// Pure parsing of what Sonos publishes; kept separate from the network so it
/// can be tested with captured records.
enum SonosAdvertisement {
    struct Record: Equatable {
        let uuid: String
        let descriptionURL: URL
    }

    /// Reads `uuid` and `location` from a `_sonos._tcp` TXT record. The
    /// location must be the speaker's own plain-HTTP description document.
    static func record(txt: [String: String]) -> Record? {
        guard let uuid = txt["uuid"], isValidUUID(uuid),
              let location = txt["location"], let url = URL(string: location),
              url.scheme == "http", url.port == 1400, url.user == nil, url.password == nil,
              url.path == "/xml/device_description.xml", url.query == nil,
              let host = url.host, !host.isEmpty else { return nil }
        return Record(uuid: uuid, descriptionURL: url)
    }

    static func isValidUUID(_ uuid: String) -> Bool {
        uuid.hasPrefix("RINCON_") && uuid.count <= 64
            && uuid.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
    }

    /// Reads the root device's identity from `device_description.xml`.
    static func speaker(description data: Data, record: Record) throws -> SonosDiscoveredSpeaker {
        guard data.count <= 256 * 1024 else { throw SonosError.responseTooLarge }
        if data.range(of: Data("<!DOCTYPE".utf8)) != nil || data.range(of: Data("<!ENTITY".utf8)) != nil {
            throw SonosError.unsafeXML
        }
        let collector = RootDeviceCollector()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = collector
        guard parser.parse() else { throw SonosError.malformedResponse }
        let fields = collector.fields
        guard fields["manufacturer"]?.hasPrefix("Sonos") == true else { throw SonosError.malformedResponse }
        // The document must describe the speaker that advertised it.
        guard fields["UDN"] == "uuid:\(record.uuid)" else { throw SonosError.malformedResponse }
        guard let model = fields["modelName"], !model.isEmpty else { throw SonosError.missingField("modelName") }
        let host = record.descriptionURL.host ?? ""
        let display = fields["displayName"].flatMap { $0.isEmpty ? nil : $0 }
            ?? model.replacingOccurrences(of: "Sonos ", with: "")
        return SonosDiscoveredSpeaker(
            speaker: SonosSpeaker(uuid: record.uuid, host: host, port: 1400, model: model,
                                  roomName: fields["roomName"] ?? display),
            displayName: display
        )
    }
}

private final class RootDeviceCollector: NSObject, XMLParserDelegate {
    private static let wanted: Set<String> = ["manufacturer", "modelName", "roomName", "displayName", "UDN"]
    private(set) var fields: [String: String] = [:]
    private var path: [String] = []
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        path.append(elementName)
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName: String?) {
        // Only direct children of root/device — not the nested sub-devices.
        if path.count == 3, path[0] == "root", path[1] == "device", Self.wanted.contains(elementName),
           fields[elementName] == nil {
            fields[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        path.removeLast()
        text = ""
    }
}

/// Finds Sonos players via Bonjour (`_sonos._tcp`), then reads each one's
/// description to learn its model and room. Runs only while a picker asks.
@MainActor
public final class SonosDiscovery {
    private let transport: SonosHTTPTransport

    public init(transport: SonosHTTPTransport = URLSessionSonosTransport()) {
        self.transport = transport
    }

    /// Browses for `duration`, then returns the players found, home-theater
    /// products first. Subwoofers (no volume of their own) are omitted unless
    /// asked for, e.g. to show the whole system.
    public func discover(duration: Duration = .seconds(4), includeSubwoofers: Bool = false) async -> [SonosDiscoveredSpeaker] {
        let records = await browse(duration: duration)
        var found: [SonosDiscoveredSpeaker] = []
        await withTaskGroup(of: SonosDiscoveredSpeaker?.self) { group in
            for record in records {
                group.addTask { [transport] in
                    guard let (status, body) = try? await transport.get(url: record.descriptionURL),
                          status == 200 else { return nil }
                    return try? SonosAdvertisement.speaker(description: body, record: record)
                }
            }
            for await speaker in group {
                if let speaker, includeSubwoofers || !speaker.isSubwoofer { found.append(speaker) }
            }
        }
        return found.sorted {
            if $0.isHomeTheater != $1.isHomeTheater { return $0.isHomeTheater }
            return ($0.speaker.roomName, $0.displayName) < ($1.speaker.roomName, $1.displayName)
        }
    }

    private func browse(duration: Duration) async -> [SonosAdvertisement.Record] {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_sonos._tcp", domain: "local."), using: .tcp)
        let records = RecordBox()
        browser.browseResultsChangedHandler = { results, _ in
            for result in results {
                guard case let .bonjour(txt) = result.metadata,
                      let record = SonosAdvertisement.record(txt: txt.dictionary) else { continue }
                records.insert(record)
            }
        }
        browser.start(queue: .main)
        try? await Task.sleep(for: duration)
        browser.cancel()
        return records.values
    }
}

private final class RecordBox: @unchecked Sendable {
    private let lock = NSLock()
    private var byUUID: [String: SonosAdvertisement.Record] = [:]

    func insert(_ record: SonosAdvertisement.Record) { lock.withLock { byUUID[record.uuid] = record } }
    var values: [SonosAdvertisement.Record] { lock.withLock { Array(byUUID.values) } }
}
