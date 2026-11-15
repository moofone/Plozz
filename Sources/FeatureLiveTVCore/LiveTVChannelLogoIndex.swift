import CoreModels
import Foundation

/// Matches lineup channels to a logo library by identity, never by resemblance.
///
/// A wrong logo misleads more than a missing one, so an ambiguous channel has
/// no match. A match chooses artwork only: it is not a channel identity, a
/// guide mapping or a reason to group feeds.
public struct LiveTVChannelLogoIndex: Sendable {
    public struct Entry: Equatable, Sendable {
        public let id: String
        public let name: String
        public let alternateNames: [String]
        /// A country code or name, normalized by `LiveTVRegionMetadata`.
        public let country: String
        public let logoURL: URL?

        public init(id: String, name: String, alternateNames: [String] = [], country: String, logoURL: URL? = nil) {
            self.id = id
            self.name = name
            self.alternateNames = alternateNames
            self.country = LiveTVRegionMetadata.country(country)
            self.logoURL = logoURL
        }
    }

    public enum Match: Equatable, Sendable {
        /// The channel's guide identity is the library's identity.
        case guideID(String)
        /// The station name is unique in the library, or unique in its country.
        case name(String)

        public var libraryID: String {
            switch self {
            case .guideID(let id), .name(let id): id
            }
        }
    }

    private let byID: [String: Entry]
    private let byKey: [String: [Entry]]

    public init(entries: [Entry]) {
        var byID: [String: Entry] = [:]
        var byKey: [String: [Entry]] = [:]
        for entry in entries {
            byID[entry.id.lowercased()] = entry
            for key in Set(([entry.name] + entry.alternateNames).map(Self.key)) where !key.isEmpty {
                byKey[key, default: []].append(entry)
            }
        }
        self.byID = byID
        self.byKey = byKey
    }

    public func logoURL(for match: Match) -> URL? { byID[match.libraryID.lowercased()]?.logoURL }

    /// - Parameter country: A country the channel's own metadata or category names.
    public func match(guideID: String?, name: String, country: String? = nil) -> Match? {
        let guideID = guideID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // An explicit identity outranks a name: providers reuse one guide for
        // backup and regional feeds of the same station.
        if let entry = byID[guideID.lowercased()] { return .guideID(entry.id) }
        let interpretation = LiveTVChannelNameInterpretation(name)
        let region = Self.country(guideID: guideID) ?? interpretation.countryCandidate
            ?? country.flatMap(LiveTVRegionMetadata.knownCountry)
        for key in Self.keys(Self.key(interpretation.stationText)) {
            guard let candidates = byKey[key] else { continue }
            let ids = Set(candidates.filter { region == nil || $0.country == region }.map(\.id))
            // Several stations share this name here; none is chosen.
            if ids.count == 1, let id = ids.first { return .name(id) }
            if !ids.isEmpty { return nil }
        }
        return nil
    }

    /// The matcher's normalized name reduced to letters, digits, `+` and `&`.
    static func key(_ text: String) -> String {
        String(LiveTVGuideMatcher().normalizedDisplayName(text)
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "&" })
    }

    /// The country in a guide identity's suffix, as in `TSN1.ca`.
    private static func country(guideID: String) -> String? {
        guard let dot = guideID.lastIndex(of: ".") else { return nil }
        let suffix = guideID[guideID.index(after: dot)...].prefix { $0 != "@" }
        return suffix.count == 2 ? LiveTVRegionMetadata.knownCountry(String(suffix)) : nil
    }

    private static let regionalFeeds = ["east", "west", "pacific", "atlantic"]

    /// The station's key, then the key of the station a regional feed belongs to.
    /// The feed keeps its own name and identity; only its artwork is the station's.
    private static func keys(_ key: String) -> [String] {
        guard !key.isEmpty else { return [] }
        let parent = regionalFeeds.first { key.hasSuffix($0) && key.count > $0.count + 2 }
            .map { String(key.dropLast($0.count)) }
        return [key] + (parent.map { [$0] } ?? [])
    }
}

extension LiveTVChannelNameInterpretation {
    /// The country the name's prefix names or could name.
    var countryCandidate: String? {
        for annotation in annotations {
            switch annotation.kind {
            case .countryHint(let country), .ambiguousGeography(let country, _): return country
            default: continue
            }
        }
        return nil
    }

    /// The name without any annotation, including those the display keeps
    /// visible. For comparison only; never shown.
    var stationText: String {
        var text = ""
        var cursor = raw.startIndex
        for annotation in annotations where annotation.range.lowerBound >= cursor {
            text += raw[cursor..<annotation.range.lowerBound] + " "
            cursor = annotation.range.upperBound
            if case .ambiguousGeography = annotation.kind {
                let rest = raw[cursor...].drop { $0.isWhitespace }
                if let delimiter = rest.first, "|│┃:".contains(delimiter) { cursor = raw.index(after: rest.startIndex) }
            }
        }
        return text + raw[cursor...]
    }
}
