import Foundation

/// What kind of lineup row a channel is, for logo matching. Computed from the name and the provider's
/// group labels alone, once per catalog build.
public enum LiveTVChannelKind: String, Equatable, Sendable {
    /// A dated game, PPV slot or bundle. It is not a channel, so no logo is matched (it belongs to the Events filter).
    case event
    /// A 24/7 single-show channel ("24/7: NCIS"); its logo is the show's title logo.
    case showLoop
    /// A free ad-supported streaming channel or provider-curated stream (AT&T, PRIME, RK, TUBI prefixes).
    case fast
    /// Everything else: a linear channel.
    case linear

    /// Provider name prefixes that mark FAST/streaming lineups. Evidence: the export's `AT&T:` (846 rows),
    /// `PRIME:` (725), `RK:` (652) and `TUBI:` (152) prefixes sit in groups of the same names.
    static let fastPrefixes: Set<String> = ["AT&T", "PRIME", "RK", "TUBI"]

    private static let shelfName = LiveTVNameRegex(#"\b(ORIGINALS?|PREMIERE|SERIES|REPLAY)\s+\d{1,2}\b|\bCINEMANIA\b"#, caseInsensitive: true)
    private static let eventName = LiveTVNameRegex(
        #"\(\d{4}-\d{2}-\d{2} \d{2}:\d{2}(?::\d{2})?\)|NO EVENT STREAMING|\bPPV EVENT\b|\bSPORTS PACK\b"#, caseInsensitive: true
    )
    private static let oneplayPrefix = LiveTVNameRegex(#"^ONEPLAY\s*[-:]?\s*"#, caseInsensitive: true)

    public static func classify(name: String, groups: [String]) -> LiveTVChannelKind {
        if isEvent(name: name, groups: groups) { return .event }
        if showLoopTitle(name: name, groups: groups) != nil { return .showLoop }
        if let prefix = namePrefix(name), fastPrefixes.contains(prefix) { return .fast }
        if shelfName.matches(name) {
            return .fast
        }
        return .linear
    }

    // MARK: Events

    /// Event slot: a group whose tokens include `PPV` (superscripts folded), a `NO EVENT STREAMING` or
    /// `PPV EVENT` name, a dated `(YYYY-MM-DD HH:MM)` title, or a sports-pack bundle. Documented in EVENTS.md;
    /// the Events filter lane owns the user-facing behaviour, this is the shared rule for logo matching.
    public static func isEvent(name: String, groups: [String]) -> Bool {
        for group in groups where tokens(of: group).contains("PPV") { return true }
        return eventName.matches(name)
    }

    static func tokens(of text: String) -> [String] {
        text.decomposedStringWithCompatibilityMapping.uppercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "+" && $0 != "/" })
            .map(String.init)
    }

    // MARK: 24/7 loops

    /// Group labels whose rows are named for a single show, though they do not say 24/7. Evidence: "US: COBRA KAI 4K",
    /// "US: BLACK MIRROR 4K" and "US: NCIS: 4K" in `US| CINEMA TV SHOWS` (312 rows) and `US| NETFLIX ON AIR` (134 rows).
    static let showGroupLabels = ["CINEMA TV SHOWS", "NETFLIX ON AIR"]

    /// The show title of a 24/7 single-show channel, or `nil` when the row is not one. A loop has a `24/7:` name
    /// prefix or sits in a group whose label starts with `24/7` (after the country prefix).
    public static func showLoopTitle(name: String, groups: [String]) -> String? {
        let hasPrefix = namePrefix(name) == "24/7"
        let inGroup = groups.contains { group in
            let label = group.split(separator: "|", maxSplits: 1).last.map(String.init) ?? group
            let folded = label.decomposedStringWithCompatibilityMapping.uppercased().trimmingCharacters(in: .whitespaces)
            return folded.hasPrefix("24/7") || showGroupLabels.contains { folded.hasPrefix($0) }
        }
        guard hasPrefix || inGroup else { return nil }
        // "24/7 MOVIES/ACTORS" (171 rows) names actors and film genres, not shows: a TV search finds 1% of them.
        if groups.contains(where: { $0.uppercased().contains("MOVIES/ACTORS") }) { return nil }
        // Group labels such as "24/7 PPV" or "24/7 DISNEY+" name a theme, not a show; the row's own title is used.
        // "ONEPLAY Paw Patrol" (120 rows in `24/7 ONEPLAY`): the leading word is the playlist's own brand, not part of the title.
        let title = oneplayPrefix.replacing(LiveTVTMDbLogoMatcher.primaryKey(name))
        return title.isEmpty ? nil : title
    }

    /// The text before the first `:` or `|` when it is short ("AT&T", "24/7", "CA EN"), upper-cased.
    static func namePrefix(_ name: String) -> String? {
        guard let end = name.firstIndex(where: { $0 == ":" || $0 == "|" }) else { return nil }
        let prefix = name[name.startIndex..<end].trimmingCharacters(in: .whitespaces).uppercased()
        return prefix.isEmpty || prefix.count > 12 ? nil : prefix
    }
}
