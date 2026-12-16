import CoreModels
import Foundation
import MetadataKit

/// A lookup identity, never a channel ID. Derived only from rows supplied to the current
/// artwork pass. It carries neither a provider identifier nor a URL and is never synced.
struct LiveTVArtworkIdentity: Hashable, Sendable {
    let country: String
    let language: String?
    let label: String
    let feed: String?

    /// Cheap to capture when building a plan. Do not classify or parse thousands of rows
    /// that already have a stored result, or retain a channel (which may carry playback URLs).
    struct Evidence: Equatable, Sendable {
        let tags: [IPTVChannelTag]
        let language: String?
        let guideName: String?
        let feed: String?

        init?(_ channel: LiveTVPrototypeChannel) {
            guard channel.source == .iptv, channel.eventSlot == nil, channel.symbol != "radio",
                  !channel.isSectionMarker, channel.tags.count <= 32,
                  (channel.language?.utf8.count ?? 0) <= 64, (channel.country?.utf8.count ?? 0) <= 64,
                  (channel.guideID?.utf8.count ?? 0) <= 512,
                  (channel.guideName?.utf8.count ?? 0) <= 512 else { return nil }
            tags = channel.tags
            language = channel.language
            guideName = channel.guideName
            if let id = channel.guideID, let at = id.firstIndex(of: "@") {
                let suffix = id[id.index(after: at)...]
                guard !suffix.isEmpty, suffix.count <= 64,
                      suffix.allSatisfy({ $0.isLetter || $0.isNumber || "-_".contains($0) }) else { return nil }
                feed = suffix.lowercased()
            } else { feed = nil }
        }
    }

    init?(_ channel: LiveTVPrototypeChannel) {
        guard let evidence = Evidence(channel) else { return nil }
        self.init(query: .init(channel: channel), evidence: evidence)
    }

    init?(query: LiveTVTMDbChannelQuery, evidence: Evidence) {
        let groups = query.groups
        guard query.name.utf8.count <= 512, !query.name.contains("://"), groups.count <= 32,
              groups.allSatisfy({ $0.utf8.count <= 512 }),
              LiveTVChannelKind.classify(name: query.name, groups: groups) == .linear else { return nil }
        let parsed = IPTVChannelName.split(query.name)
        let tags = parsed.tags + evidence.tags
        var countries = Set(tags.compactMap(\.country))
        var languages = Set(tags.compactMap(\.language))
        if let language = evidence.language, !language.isEmpty {
            guard language.allSatisfy({ $0.isLetter || $0 == "-" }) else { return nil }
            languages.insert(language.uppercased())
        }
        if let code = LiveTVTMDbLogoMatcher.country(for: .init(name: query.name)) { countries.insert(code) }
        if let declared = query.country, !declared.isEmpty {
            guard let code = LiveTVTMDbLogoMatcher.country(for: .init(name: "", country: declared)) else { return nil }
            countries.insert(code)
        }
        for group in groups {
            if let code = LiveTVTMDbLogoMatcher.country(for: .init(name: group)) { countries.insert(code) }
            languages.formUnion(IPTVChannelName.split(group).tags.compactMap(\.language))
        }
        if let guide = evidence.guideName, !guide.isEmpty {
            let other = IPTVChannelName.split(guide)
            guard Self.label(other.name) == Self.label(parsed.name) else { return nil }
            countries.formUnion(other.tags.compactMap(\.country))
            languages.formUnion(other.tags.compactMap(\.language))
        }
        guard countries.count == 1, let country = countries.first, languages.count <= 1,
              LiveTVTMDbLogoMatcher.country(for: query) == country else { return nil }

        // The alternate brand key drops cities, dial numbers and parentheses. Keep all three,
        // plus shifts, punctuation, language and feed qualifiers, even when that costs a hit.
        let label = Self.label(parsed.name)
        guard label.count >= 3, label.contains(where: \.isLetter),
              LiveTVTMDbLogoMatcher.isUsableBrandPrefix(label) else { return nil }
        self.country = country
        language = languages.first
        self.label = label
        feed = evidence.feed
    }

    private static func label(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}

/// Positive public results only. A matching label is not enough: require the same
/// candidate evidence and directory snapshot. A pass ends with its input lineup.
struct LiveTVArtworkLookup<Value> {
    private struct Hit {
        let date: Date
        let snapshot: UUID?
        let candidates: [LiveTVTMDbCandidate]
        let value: Value
    }
    private var hits: [LiveTVArtworkIdentity: Hit] = [:]

    mutating func record(_ value: Value, for key: LiveTVArtworkIdentity?, date: Date,
                         snapshot: UUID? = nil, candidates: [LiveTVTMDbCandidate]) {
        guard let key, !candidates.isEmpty else { return }
        hits[key] = Hit(date: date, snapshot: snapshot, candidates: candidates, value: value)
    }

    func result(for key: LiveTVArtworkIdentity?, date: Date, snapshot: UUID? = nil,
                candidates: [LiveTVTMDbCandidate]) -> Value? {
        guard let key, let hit = hits[key], hit.date == date, hit.snapshot == snapshot,
              hit.candidates == candidates else { return nil }
        return hit.value
    }
}
