import Foundation

public struct LiveTVProgramSearchMatcher: Sendable {
    let tokens: [String]

    public init(_ query: String) {
        tokens = Self.words(String(query.prefix(2_048))).prefix(12).map { String($0.prefix(128)) }
    }

    public func matches(_ title: String) -> Bool {
        guard !tokens.isEmpty else { return false }
        let words = Self.words(title)
        return tokens.allSatisfy { token in words.contains { $0.hasPrefix(token) } }
    }

    /// Every word in the programme's title or subtitle.
    public func matchesName(_ program: LiveTVPrototypeProgram) -> Bool {
        guard !tokens.isEmpty else { return false }
        // Most programmes hold none of the words: a substring search rejects them before the name is split into words.
        guard tokens.allSatisfy({ token in
            Self.mayContain(program.title, token) || (!program.subtitle.isEmpty && Self.mayContain(program.subtitle, token))
        }) else { return false }
        return matches(program.subtitle.isEmpty ? program.title : program.title + " " + program.subtitle)
    }

    /// Every word somewhere in what Plozz holds about the programme; the words may be in different fields.
    public func matchesAnyField(_ program: LiveTVPrototypeProgram) -> Bool {
        guard !tokens.isEmpty else { return false }
        if matchesName(program) { return true }
        guard program.details != nil else { return false }
        let fields = LiveTVProgramSearchText.fields(program)
        // Most programmes hold none of the words: a substring search rejects them before any text is split.
        guard tokens.allSatisfy({ token in fields.contains { Self.mayContain($0, token) } }) else { return false }
        return matches(fields.joined(separator: " "))
    }

    private static func mayContain(_ text: String, _ token: String) -> Bool {
        let text = LiveTVProgramSearchText.joiningApostrophes(text)
        return text.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Apostrophes join a word rather than split it ("Grey's" is "greys"), as in `LiveTVSearchPhrase`.
    static func words(_ text: String) -> [String] {
        LiveTVProgramSearchText.joiningApostrophes(text)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// The searchable text of one programme: its name (title and subtitle), ranked first, and its other metadata.
/// Indexed as words only (`program_text_*`); the readable copy stays in the sealed programme payload.
struct LiveTVProgramSearchText {
    let name: String
    let details: String

    init(_ program: LiveTVPrototypeProgram) {
        name = Self.joiningApostrophes(program.title + " " + program.subtitle)
        details = Self.joiningApostrophes(Self.fields(program).dropFirst(2).joined(separator: " "))
    }

    /// Title, subtitle, then every other searchable field.
    static func fields(_ program: LiveTVPrototypeProgram) -> [String] {
        var fields = [program.title, program.subtitle]
        guard let details = program.details else { return fields }
        if let description = details.description { fields.append(description) }
        if let episode = details.episode { fields.append(episode) }
        fields += details.categories
        fields += details.languages
        if let rating = details.rating { fields.append(rating) }
        return fields
    }

    static func joiningApostrophes(_ text: String) -> String {
        guard text.contains(where: { $0 == "'" || $0 == "\u{2019}" }) else { return text }
        return text.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
    }

    /// FTS5 expressions over `program_text_*`: every token as a word prefix, in the name only or in any field.
    static func nameExpression(_ tokens: [String]) -> String { "{name} : (\(anyExpression(tokens)))" }
    static func anyExpression(_ tokens: [String]) -> String {
        tokens.map { "\"\($0.prefix(128))\"*" }.joined(separator: " AND ")
    }
}

/// Bounded merge for already-cached native programmes; never sort/materialize a
/// second full catalogue on the main actor just to display the first 100 matches.
public struct LiveTVProgramSearchResults: Sendable {
    /// The most programmes one search returns. The search guide asks for this many so that every channel airing a match in
    /// its window is listed: a common word ("news") names more than a page, and a page cut short lists whichever channels'
    /// programmes happened to come first.
    public static let maximumLimit = 2_000

    let limit: Int
    private var heap: [LiveTVPrototypeProgram] = []
    private var ids: Set<String> = []

    init(limit: Int) { self.limit = min(max(0, limit), Self.maximumLimit) }

    mutating func insert(_ program: LiveTVPrototypeProgram) {
        guard limit > 0, !ids.contains(program.id) else { return }
        if heap.count < limit {
            heap.append(program)
            ids.insert(program.id)
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard Self.precedes(heap[parent], heap[child]) else { break }
                heap.swapAt(parent, child)
                child = parent
            }
        } else {
            guard Self.precedes(program, heap[0]) else { return }
            ids.remove(heap[0].id)
            heap[0] = program
            ids.insert(program.id)
            var parent = 0
            while parent * 2 + 1 < heap.count {
                var child = parent * 2 + 1
                if child + 1 < heap.count, Self.precedes(heap[child], heap[child + 1]) { child += 1 }
                guard Self.precedes(heap[parent], heap[child]) else { break }
                heap.swapAt(parent, child)
                parent = child
            }
        }
    }

    var sorted: [LiveTVPrototypeProgram] { heap.sorted(by: Self.precedes) }

    private static func precedes(_ lhs: LiveTVPrototypeProgram, _ rhs: LiveTVPrototypeProgram) -> Bool {
        lhs.start == rhs.start ? lhs.id < rhs.id : lhs.start < rhs.start
    }
}

/// Name matches and details-only matches, each bounded and ordered by start, joined names first.
struct LiveTVProgramSearchGroups: Sendable {
    let limit: Int
    private(set) var names: LiveTVProgramSearchResults
    private(set) var details: LiveTVProgramSearchResults

    init(limit: Int) {
        self.limit = min(max(0, limit), LiveTVProgramSearchResults.maximumLimit)
        names = LiveTVProgramSearchResults(limit: self.limit)
        details = LiveTVProgramSearchResults(limit: self.limit)
    }

    mutating func insert(_ program: LiveTVPrototypeProgram, matcher: LiveTVProgramSearchMatcher) {
        if matcher.matchesName(program) { names.insert(program) } else { details.insert(program) }
    }

    mutating func formUnion(_ other: LiveTVProgramSearchGroups) {
        for program in other.names.sorted { names.insert(program) }
        for program in other.details.sorted { details.insert(program) }
    }

    var sorted: [LiveTVPrototypeProgram] {
        let leading = names.sorted
        let named = Set(leading.map(\.id))
        return leading + details.sorted.filter { !named.contains($0.id) }.prefix(limit - leading.count)
    }
}

/// Programme search results grouped the way the search page shows them.
///
/// "find channels with hockey" asks which channels are showing hockey: programmes named by the search that are airing
/// now come first, one per channel, so selecting one tunes to it. Later airings follow, then programmes that only
/// mention the search in their details.
public struct LiveTVProgramSearchSections: Equatable, Sendable {
    /// Named by the search and airing at `now`, at most one per channel, in result order.
    public let onNow: [LiveTVPrototypeProgram]
    /// Named by the search and not in `onNow`: later airings, and further programmes on a channel already listed.
    public let named: [LiveTVPrototypeProgram]
    /// Matching only in their details (description, episode, categories).
    public let mentioned: [LiveTVPrototypeProgram]

    public init(programs: [LiveTVPrototypeProgram], query: String, now: Date) {
        let matchers = LiveTVSearchPhrase(query).readings.map(LiveTVProgramSearchMatcher.init)
        var onNow: [LiveTVPrototypeProgram] = []
        var named: [LiveTVPrototypeProgram] = []
        var mentioned: [LiveTVPrototypeProgram] = []
        var airingChannels = Set<String>()
        for program in programs {
            guard matchers.contains(where: { $0.matchesName(program) }) else {
                mentioned.append(program)
                continue
            }
            if program.start <= now, now < program.end, airingChannels.insert(program.channelID).inserted {
                onNow.append(program)
            } else {
                named.append(program)
            }
        }
        self.onNow = onNow
        self.named = named
        self.mentioned = mentioned
    }

    public var isEmpty: Bool { onNow.isEmpty && named.isEmpty && mentioned.isEmpty }
}
