import CoreModels
import Foundation

/// The place a regional channel feed serves ("CBC HALIFAX HD" is Halifax; "VIP: FRANCE 3 BRETAGNE" is Bretagne), read from
/// the row's name against the known places (`LiveTVPlaceNames`). The answer is always a canonical place from that table,
/// never text taken from the row.
///
/// Only linear and FAST rows have a region. An event, a 24/7 show loop, a radio station or a section marker names a team, a title
/// or a venue, not a place it serves.
public enum LiveTVChannelRegion {
    /// The canonical places of the row, in the order the name lists them ("ICI TELE OTTAWA-GATINEAU" → Ottawa, Gatineau); empty when none.
    public static func places(for channel: LiveTVPrototypeChannel, country: String? = nil) -> [String] {
        let groups = channel.groups ?? [channel.category]
        let resolved = country ?? inferredCountry(channel: channel, groups: groups)
        return places(name: channel.name, groups: groups, country: resolved)
    }

    /// One place for a label or a tag: the places joined by a hyphen ("Ottawa-Gatineau"); `nil` when the row has no region.
    public static func region(for channel: LiveTVPrototypeChannel) -> String? {
        label(for: places(for: channel))
    }

    public static func label(for places: [String]) -> String? {
        places.isEmpty ? nil : places.joined(separator: "-")
    }

    public static func places(name: String, groups: [String], country: String? = nil) -> [String] {
        let resolved = country ?? inferredCountry(name: name, groups: groups)
        let places = LiveTVRegionParser.places(inRawName: name, country: resolved)
        // Most rows name no place. Only a potential region needs the more expensive kind exclusion rules.
        guard !places.isEmpty else { return [] }
        switch LiveTVChannelKind.classify(name: name, groups: groups) {
        case .linear, .fast:
            return places
        case .sectionMarker, .event, .radio, .showLoop:
            return []
        }
    }

    private static func inferredCountry(channel: LiveTVPrototypeChannel, groups: [String]) -> String? {
        if let code = channel.country.flatMap({ LiveTVPrototypeChannel.metadataValues($0).first })?.uppercased(), !code.isEmpty {
            return code == "UK" ? "GB" : code
        }
        if let tagCode = channel.tags.lazy.compactMap(\.country).first?.uppercased() {
            return tagCode == "UK" ? "GB" : tagCode
        }
        return inferredCountry(name: channel.name, groups: groups)
    }

    private static func inferredCountry(name: String, groups: [String]) -> String? {
        for group in groups {
            if let bar = group.firstIndex(of: "|") {
                let raw = group[..<bar].trimmingCharacters(in: .whitespaces).uppercased()
                let code = raw == "UK" ? "GB" : raw
                if code == "CA" || code == "US" || LiveTVPlaceNames.countryTables[code] != nil {
                    return code
                }
            }
        }
        if let code = IPTVChannelName.split(name).tags.lazy.compactMap(\.country).first?.uppercased() {
            return code == "UK" ? "GB" : code
        }
        return nil
    }
}
