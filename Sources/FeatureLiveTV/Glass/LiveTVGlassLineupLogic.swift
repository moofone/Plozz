import CoreGraphics
import FeatureLiveTVCore
import Foundation

/// The My Channels set-up page's geometry (the mockup's `lineupLayout` and `spLayout`, 1080p units). The page is the whole screen less a
/// 40 margin, padded 48; sections are rows of a label column and a content column.
enum LiveTVGlassLineupMetrics {
    static let margin: CGFloat = 40
    static let padding: CGFloat = 48
    static let cornerRadius: CGFloat = 44
    static let titleSize: CGFloat = 34
    static let titleHeight: CGFloat = 52
    static let countSize: CGFloat = 26
    static let subtitleSize: CGFloat = 25
    static let fontSize: CGFloat = 26
    static let sublabelSize: CGFloat = 22
    static let noteSize: CGFloat = 23
    static let noteLineHeight: CGFloat = 31
    static let labelSize: CGFloat = 24
    static let chipHeight: CGFloat = 56
    static let fieldWidth: CGFloat = 520
    static let rowHeight: CGFloat = 76
    static let rowHeightPlain: CGFloat = 60
    static let rowRadius: CGFloat = 22
    static let rowGap: CGFloat = 14
    static let sourceRowHeight: CGFloat = 64
    static let sourceRowGap: CGFloat = 8
    static let labelColumn: CGFloat = 250
    static let sectionGap: CGFloat = 30
    static let chipInset: CGFloat = 18
    static let chipGapX: CGFloat = 22
    static let chipGapY: CGFloat = 2
    static let bottomFade: CGFloat = 70
    /// A focused chip or row is a white card with this corner radius, as a fraction of the font size (the mockup's `.55em`).
    static let focusRadiusFactor: CGFloat = 0.55

    /// The search row's top: padding, the title row, 14, the subtitle line (34) and 22.
    static var fixedRowTop: CGFloat { padding + titleHeight + 14 + 34 + 22 }
    /// Under the search row, 18 before the sections.
    static var fixedHeight: CGFloat { fixedRowTop + chipHeight + 18 }
    /// A Logo Sources or Guide Sources page has no search row: its list starts where the search row would.
    static var sourcePageTop: CGFloat { fixedRowTop }

    /// The sheet's size in units for a canvas of `canvas` units: 40 all round.
    static func sheetSize(canvas: CGSize) -> CGSize {
        CGSize(width: canvas.width - 2 * margin, height: canvas.height - 2 * margin)
    }
}

/// Which sections My Channels shows, in order. A search hides Providers, Logos and Guide and Always Keep and narrows the places.
enum LiveTVGlassLineupSection: String, Equatable {
    case providers, logosAndGuide, countries, regions, withoutCountry, adult, alwaysKeep

    @MainActor static func visible(state: LiveTVLineupState, query: String, isKidsProfile: Bool) -> [LiveTVGlassLineupSection] {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let isKids = isKidsProfile || state.isKidsProfile
        var result: [LiveTVGlassLineupSection] = []
        if !searching {
            if state.showsPlaysFirst { result.append(.providers) }
            // A Kids profile never sees Logo Sources or Guide Sources (the guide order is shared by the whole device).
            if !isKids { result.append(.logosAndGuide) }
        }
        for section in state.sections(query: query) where !(section.kind == .adult && isKids) {
            switch section.kind {
            case .countries: result.append(.countries)
            case .regions: result.append(.regions)
            case .withoutCountry: result.append(.withoutCountry)
            case .adult: result.append(.adult)
            }
        }
        if !searching { result.append(.alwaysKeep) }
        return result
    }
}

/// What the page says, in one place so the copy can be reviewed and tested.
enum LiveTVGlassLineupText {
    static var title: String { String(localized: "My Channels") }
    static var subtitle: String { String(localized: "Only these channels are loaded, given guides and searched.") }
    static var findCountry: String { String(localized: "Find a country") }
    static var apply: String { String(localized: "Apply") }
    static var withoutCountryNote: String { String(localized: "Kept unless you remove them — the 4K groups are here.") }
    static var adultNote: String { String(localized: "Off unless turned on with the Parental PIN. Never on Kids profiles.") }
    static var alwaysKeep: String { String(localized: "Always Keep") }
    static var providers: String { String(localized: "Providers") }
    static var logosAndGuide: String { String(localized: "Logos and Guide") }
    static var playsFirst: String { String(localized: "Plays First") }
    static var roundRobin: String { String(localized: "Round Robin") }
    static var bestQuality: String { String(localized: "Best Quality") }
    static var bestQualityNote: String { String(localized: "The sharper stream plays. If they’re the same, they take turns.") }
    static var on: String { String(localized: "On") }
    static var off: String { String(localized: "Off") }
    static var allOff: String { String(localized: "All off") }
    static var resetOrder: String { String(localized: "Reset to Default Order") }

    static func title(of section: LiveTVGlassLineupSection) -> String {
        switch section {
        case .providers: providers
        case .logosAndGuide: logosAndGuide
        case .countries: String(localized: "Countries")
        case .regions: String(localized: "Regions")
        case .withoutCountry: String(localized: "Without a Country")
        case .adult: String(localized: "Adult")
        case .alwaysKeep: alwaysKeep
        }
    }

    static func count(kept: Int, total: Int) -> String {
        String(localized: "\(kept.formatted()) of \(total.formatted()) channels")
    }

    static func noMatch(_ query: String) -> String { String(localized: "No countries match “\(query)”") }

    // MARK: Plays First

    private static func names(_ names: [String]) -> String {
        ListFormatter.localizedString(byJoining: names)
    }

    static func playsFirstSubtitle(providerNames: [String]) -> String {
        String(localized: "When \(names(providerNames)) both have a channel")
    }

    /// The value on the right of the row.
    static func playsFirstValue(_ choice: LiveTVPlaysFirst.Choice?, providerName: (String) -> String) -> String {
        switch choice {
        case .provider(let id)?: providerName(id)
        case .roundRobin?: roundRobin
        case .bestQuality?: bestQuality
        case nil: ""
        }
    }

    /// The line under the row: what the choice does.
    static func playsFirstNote(_ choice: LiveTVPlaysFirst.Choice?, providerNames: [String], providerName: (String) -> String) -> String {
        switch choice {
        case .provider(let id)?: String(localized: "\(providerName(id)) always plays.")
        case .roundRobin?: String(localized: "\(names(providerNames)) take turns.")
        case .bestQuality?: bestQualityNote
        case nil: ""
        }
    }

    // MARK: Logo Sources and Guide Sources

    static func pageTitle(_ kind: LiveTVSourcePriorityKind) -> String {
        switch kind {
        case .logo: String(localized: "Logo Sources")
        case .guide: String(localized: "Guide Sources")
        }
    }

    static func pageSubtitle(_ kind: LiveTVSourcePriorityKind) -> String {
        switch kind {
        case .logo: String(localized: "Each channel takes its logo from the first source below that has one.")
        case .guide: String(localized: "Each channel takes its listings from the first source below that has them.")
        }
    }

    static func sourceName(_ id: String) -> String {
        switch id {
        case LiveTVSourcePriorityKind.tmdbID: String(localized: "TMDB")
        case LiveTVSourcePriorityKind.wikidataID: String(localized: "Wikipedia")
        case LiveTVSourcePriorityKind.guideIconsID: String(localized: "Guide Icons")
        case LiveTVSourcePriorityKind.providerGuidesID: String(localized: "Provider Listings")
        case LiveTVSourcePriorityKind.extraGuidesID: "iptv-org"
        default: id
        }
    }

    /// The line under the row on My Channels: the first two sources that are on, how many more, how many are off.
    static func sourceSummary(_ entries: [LiveTVSourcePriority.Entry]) -> String {
        let on = entries.filter(\.isOn).map { sourceName($0.id) }
        guard !on.isEmpty else { return allOff }
        var parts = Array(on.prefix(2))
        if on.count > 2 { parts.append("+\(on.count - 2)") }
        let off = entries.count - on.count
        let line = parts.joined(separator: ", ")
        return off > 0 ? line + " · " + String(localized: "\(off) off") : line
    }

    /// The count under a source's name on its page; `nil` while it is not known.
    static func sourceCount(_ kind: LiveTVSourcePriorityKind, id: String, counts: LiveTVSourceCounts) -> String? {
        guard let count = counts.count(kind, id: id) else { return nil }
        switch kind {
        case .logo: return String(localized: "\(count.formatted()) logos")
        case .guide: return String(localized: "\(count.formatted()) channels with listings")
        }
    }

    static func sourceNotes(_ kind: LiveTVSourcePriorityKind, moving: String?) -> [String] {
        let first = moving.map { String(localized: "↑ ↓ moves \($0). Select puts it here; Back puts it back.") }
            ?? String(localized: "Select turns a source on or off. Hold Select to move it.")
        var second = String(localized: "A source that’s off is skipped, not removed.")
        if kind == .logo { second += " " + String(localized: "With every source off, channels show their names.") }
        return [first, second, String(localized: "Providers and extra guides are removed where you added them.")]
    }

    struct KeepRow: Equatable {
        let keep: LiveTVLineupKeep
        let title: String
        let note: String?
        var height: CGFloat { note == nil ? LiveTVGlassLineupMetrics.rowHeightPlain : LiveTVGlassLineupMetrics.rowHeight }
    }

    static var keepRows: [KeepRow] {
        [
            KeepRow(keep: .favouritesAndRecents, title: String(localized: "Favourites and Recently Watched"), note: nil),
            KeepRow(keep: .liveEvents, title: String(localized: "All Live Events"), note: String(localized: "From every country")),
            KeepRow(keep: .searchLeftOut, title: String(localized: "Left-out Channels in Search"), note: String(localized: "By name only, without guide"))
        ]
    }
}
