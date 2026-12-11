import Foundation

/// Identifies the iptv-org station a Live TV row carries, from the bundled local snapshot.
/// Ambiguous names and feeds deliberately produce no answer.
public final class IPTVOrgStationDirectory: @unchecked Sendable {
    public struct GuideMapping: Sendable, Equatable {
        public let feed: String
        public let provider: LiveTVGuideProvider
        public let guideID: String
    }
    public struct Station: Sendable, Equatable {
        public let id: String
        public let country: String
        public let name: String
        public let altNames: [String]
        public let feeds: [String]
        public let callSigns: [String]
        public let guides: [String: [GuideMapping]]
    }
    private struct Snapshot: Decodable {
        let stations: [Record]
        struct Record: Decodable {
            let id: String; let country: String; let name: String; let altNames: [String]
            let feeds: [String]; let callSigns: [String]; let guides: [Mapping]
        }
        struct Mapping: Decodable { let feed: String; let provider: String; let id: String }
    }
    private let lock = NSLock()
    private var loaded: [String: Station]?
    private var namesByCountry: [String: Set<String>]?
    private var stationsByFoldedID: [String: Station]?
    private var stationsByCallSign: [String: [Station]]?
    private let supplied: [String: Station]?
    public static let shared = IPTVOrgStationDirectory()

    public init() { supplied = nil }

    /// Internal fixture seam; production loads the immutable bundle resource lazily.
    init(stations: [Station]) { supplied = Dictionary(uniqueKeysWithValues: stations.map { ($0.id, $0) }) }

    public func stationID(for channel: LiveTVPrototypeChannel) -> IPTVOrgStationID? {
        let rows = records()
        let country = rowCountry(channel)
        if let explicit = IPTVOrgStationID(channel.guideID), let station = lookup(explicit.channelID, in: rows),
           Self.normalizedCountry(explicit.country) == station.country, country == nil || station.country == country {
            if let feed = explicit.feedID, !station.feeds.isEmpty,
               !station.feeds.contains(where: { $0.caseInsensitiveCompare(feed) == .orderedSame }) { return nil }
            if requiresOwnFeed(channel.guideName ?? channel.name),
               let feed = explicit.feedID, feedHint(channel.guideName ?? channel.name, known: [feed]) == nil { return nil }
            if explicit.feedID == nil {
                let inferred = feedHint(channel.guideName ?? channel.name, known: station.feeds)
                if requiresOwnFeed(channel.guideName ?? channel.name), inferred == nil { return nil }
                if let inferred { return IPTVOrgStationID("\(explicit.channelID)@\(inferred)") }
            }
            return explicit
        }
        guard let country else { return nil }
        let name = channel.guideName ?? channel.name
        let key = Self.key(Self.stationName(name))
        guard !key.isEmpty else { return nil }
        var candidates = nameIndex(in: rows)[country + "|" + key] ?? []
        // Call signs are strong, explicit identifiers, but only when the bundled database
        // has a unique station entry declaring that exact hint.
        let sign = Self.callSign(name)
        if let sign, key == Self.key(sign) {
            let signed = callSignIndex(in: rows)[sign] ?? []
            let inCountry = signed.filter { $0.country == country }
            if inCountry.count == 1 { candidates = [inCountry[0].id] }
            else if !inCountry.isEmpty { return nil }
        }
        guard candidates.count == 1, let id = candidates.first, let station = rows[id] else { return nil }
        let feed = feedHint(name, known: station.feeds)
        if requiresOwnFeed(name), feed == nil { return nil }
        return IPTVOrgStationID(feed.map { "\(id)@\($0)" } ?? id)
    }

    public func station(for stationID: IPTVOrgStationID) -> Station? { lookup(stationID.channelID, in: records()) }

    public func guideID(for stationID: IPTVOrgStationID, provider: LiveTVGuideProvider) -> String? {
        guard let station = station(for: stationID), let mappings = station.guides[provider.rawValue] else { return nil }
        if let feed = stationID.feedID {
            let selected = mappings.filter { $0.feed.caseInsensitiveCompare(feed) == .orderedSame }
            if Set(selected.map(\.guideID)).count == 1 { return selected.first?.guideID }
            let generic = mappings.filter { $0.feed == "*" }
            return Set(generic.map(\.guideID)).count == 1 ? generic.first?.guideID : nil
        }
        let ids = Set(mappings.map(\.guideID))
        return ids.count == 1 ? ids.first : nil
    }

    private func nameIndex(in rows: [String: Station]) -> [String: Set<String>] {
        lock.lock(); defer { lock.unlock() }
        if let namesByCountry { return namesByCountry }
        var index: [String: Set<String>] = [:]
        for station in rows.values {
            for name in [station.name] + station.altNames {
                let key = Self.key(Self.stationName(name))
                if !key.isEmpty { index[station.country + "|" + key, default: []].insert(station.id) }
            }
        }
        namesByCountry = index
        return index
    }

    private func lookup(_ id: String, in rows: [String: Station]) -> Station? {
        if let exact = rows[id] { return exact }
        lock.lock(); defer { lock.unlock() }
        if stationsByFoldedID == nil {
            stationsByFoldedID = Dictionary(rows.values.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        }
        return stationsByFoldedID?[id.lowercased()]
    }

    private func callSignIndex(in rows: [String: Station]) -> [String: [Station]] {
        lock.lock(); defer { lock.unlock() }
        if let stationsByCallSign { return stationsByCallSign }
        var index: [String: [Station]] = [:]
        for station in rows.values {
            for sign in station.callSigns { index[sign.uppercased(), default: []].append(station) }
        }
        stationsByCallSign = index
        return index
    }
    private func records() -> [String: Station] {
        lock.lock(); defer { lock.unlock() }
        if let supplied { return supplied }
        if let loaded { return loaded }
        let decoded = DispatchQueue.global(qos: .utility).sync { () -> Snapshot? in
            guard let url = Bundle.module.url(forResource: "iptv-org-stations", withExtension: "json"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Snapshot.self, from: data)
        }
        guard let decoded else { loaded = [:]; return [:] }
        loaded = Dictionary(uniqueKeysWithValues: decoded.stations.map { row in
            var guides: [String: [GuideMapping]] = [:]
            for map in row.guides {
                guard let provider = LiveTVGuideProvider(rawValue: map.provider) else { continue }
                guides[provider.rawValue, default: []].append(.init(feed: map.feed, provider: provider, guideID: map.id))
            }
            return (row.id, Station(id: row.id, country: row.country, name: row.name, altNames: row.altNames,
                                    feeds: row.feeds, callSigns: row.callSigns, guides: guides))
        })
        return loaded!
    }

    private func rowCountry(_ channel: LiveTVPrototypeChannel) -> String? {
        if let country = channel.country?.uppercased(), country.count == 2 { return country }
        for group in channel.categories {
            if let match = group.range(of: #"^([A-Z]{2})\|"#, options: .regularExpression) {
                let value = String(group[match]).prefix(2)
                if value.count == 2 { return String(value) }
            }
        }
        return nil
    }
    private static func normalizedCountry(_ value: String) -> String { value.uppercased() == "UK" ? "GB" : value.uppercased() }

    private static func stationName(_ value: String) -> String {
        let parsed = IPTVChannelName.split(value).name
        return parsed.replacingOccurrences(
            of: #"(?i)\s+(?:east|west|pacific|\+\s*1)$"#, with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func feedHint(_ name: String, known: [String]) -> String? {
        let parsed = IPTVChannelName.split(name).name
        let hints: [(String, Set<String>)] = [("east", ["east"]), ("west", ["west"]),
                                             ("pacific", ["pacific"]), ("+1", ["plus1", "1"])]
        guard let hint = hints.first(where: { parsed.range(of: #"(?i)(?:^|\s)" + NSRegularExpression.escapedPattern(for: $0.0) + #"$"#,
                                                       options: .regularExpression) != nil }) else { return nil }
        return known.first(where: { hint.1.contains($0.lowercased()) })
    }

    private func requiresOwnFeed(_ name: String) -> Bool {
        let parsed = IPTVChannelName.split(name).name
        return parsed.range(of: #"(?i)(?:^|\s)(?:west|pacific|\+\s*\d+)$"#, options: .regularExpression) != nil
    }
    private static func key(_ value: String) -> String {
        value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
    private static func callSign(_ value: String) -> String? {
        guard let range = value.range(of: #"\b[KW][A-Z]{3}(?:-DT)?\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(value[range]).uppercased().replacingOccurrences(of: "-DT", with: "")
    }
}
