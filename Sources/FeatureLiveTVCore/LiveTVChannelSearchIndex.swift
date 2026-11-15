import CoreModels
import Foundation

/// An in-memory index of a lineup's channels by tag and by word.
///
/// Built once per lineup, then read on every keystroke. Each tag and each word
/// holds the ascending positions of the channels that carry it; a query
/// combines them as bit sets, so filtering tens of thousands of channels costs
/// a few passes over a few kilobytes. It holds positions, never channels.
public struct LiveTVChannelSearchIndex: Sendable {
    public typealias Tag = LiveTVChannelTag

    public struct Entry: Sendable {
        public let name: String
        public let category: String
        public let guideID: String?
        /// The provider marks the entry as adult content.
        public let isAdult: Bool

        public init(name: String, category: String, guideID: String? = nil, isAdult: Bool = false) {
            self.name = name
            self.category = category
            self.guideID = guideID
            self.isAdult = isAdult
        }
    }

    public struct Suggestion: Equatable, Sendable {
        public let tag: Tag
        /// How many channels remain if this tag is added to the current filters.
        public let count: Int
    }

    /// A lineup word used by fewer channels than this is found by typing it but never suggested.
    ///
    /// Only channels count, not event slots: a slot's name is a fixture, a date
    /// and a time, which are found by typing them but describe no kind of channel.
    public static let minimumSuggestedWordCount = 20

    /// The number of indexed channels.
    public let count: Int
    private let tags: [Tag: [UInt32]]
    /// Every channel that is not adult content.
    private let notAdult: Bits
    /// Sorted, for prefix lookup.
    private let words: [String]
    private let wordPostings: [[UInt32]]
    /// Whether each word is offered as a tag of its own.
    private let wordIsSuggested: [Bool]
    /// Curated tags by each of their words, sorted by word.
    private let tagWords: [(word: String, tag: Tag, isName: Bool)]

    /// A tag is offered for its name as soon as typing starts, and for another of its words from this length.
    static let minimumAliasPrefix = 4

    public init(entries: [Entry], geography: LiveTVLineupGeography? = nil) {
        count = entries.count
        var contexts: [String: LiveTVChannelLabels.Category] = [:]
        for entry in entries where contexts[entry.category] == nil { contexts[entry.category] = .init(entry.category) }
        let geography = geography ?? LiveTVLineupGeography(channels: entries.lazy.map {
            (name: $0.name, category: contexts[$0.category], guideID: $0.guideID)
        })
        var categories: [String: (labels: LiveTVCategoryLabels, words: [String])] = [:]
        for (name, context) in contexts {
            let labels = LiveTVCategoryLabels(context.interpretation, geography: geography)
            categories[name] = (labels, Self.terms(labels.title ?? ""))
        }

        var tags: [Tag: [UInt32]] = [:]
        var postings: [String: [UInt32]] = [:]
        var channelUses: [String: Int] = [:]
        for (position, entry) in entries.enumerated() {
            let position = UInt32(position)
            let labels = LiveTVChannelLabels(
                name: entry.name, category: contexts[entry.category], guideID: entry.guideID, geography: geography
            )
            let category = categories[entry.category]
            var words = Self.terms(labels.name.nameWithoutGeography)
            if let category { words += category.words }
            for word in Set(words) {
                postings[word, default: []].append(position)
                if labels.kind != .event { channelUses[word, default: 0] += 1 }
            }
            for tag in LiveTVChannelTagVocabulary.tags(
                labels: labels, category: category?.labels, words: words, isAdult: entry.isAdult
            ) {
                tags[tag, default: []].append(position)
            }
        }
        self.tags = tags
        var notAdult = Bits(ones: count)
        notAdult.remove(tags[LiveTVChannelTagVocabulary.adult] ?? [])
        self.notAdult = notAdult
        words = postings.keys.sorted()
        wordPostings = words.map { postings[$0] ?? [] }
        tagWords = tags.keys.flatMap { tag in
            let name = tag.value.uppercased()
            return Set([name] + LiveTVChannelTagVocabulary.aliases(of: tag)).map { (word: $0, tag: tag, isName: $0 == name) }
        }.sorted { $0.word < $1.word }
        let curated = Set(tagWords.map(\.word))
        wordIsSuggested = words.map { word in
            channelUses[word, default: 0] >= Self.minimumSuggestedWordCount && word.count > 2
                // A time, a resolution or an offset is not a subject; a country has its own tag.
                && word.first?.isLetter == true && !curated.contains(word)
                && LiveTVRegionMetadata.knownCountry(word) == nil
        }
    }

    /// The positions of the channels that carry every tag and match every typed term, ascending.
    ///
    /// A term matches a channel when one of its words begins with it, or when it
    /// is a word for one of the channel's tags (`cartoon` finds a kids' channel).
    ///
    /// Adult channels are left out of every answer unless `includingAdult` is
    /// set, so no word or tag can bring one up by accident.
    public func matches(text: String = "", tags selected: [Tag] = [], includingAdult: Bool = false) -> [Int] {
        bits(terms: Self.terms(text), tags: selected, includingAdult: includingAdult).positions
    }

    /// The tags worth offering next, most used first.
    ///
    /// The last term of `text` is what the viewer is typing: tags and lineup
    /// words that begin with it are offered, each counted within the channels
    /// the other terms and the selected tags already leave. Text ending in a
    /// space, or no text, offers the most used tags of the known kinds.
    public func suggestions(
        text: String = "", tags selected: [Tag] = [], includingAdult: Bool = false, limit: Int = 12
    ) -> [Suggestion] {
        var terms = Self.terms(text)
        let typing = text.last.map { !$0.isWhitespace } == true ? terms.popLast() ?? "" : ""
        let current = bits(terms: terms, tags: selected, includingAdult: includingAdult)
        let total = current.count
        var counts: [Tag: Int] = [:]
        // `ki` offers kids, not movies for `KINO`.
        let aliasesCount = typing.count >= Self.minimumAliasPrefix
        for entry in tagWords[range(of: typing, in: tagWords.lazy.map(\.word))]
        where counts[entry.tag] == nil && (entry.isName || aliasesCount) {
            counts[entry.tag] = current.count(of: tags[entry.tag] ?? [])
        }
        // Facets with no words of their own (a country, a quality) are offered only before typing starts.
        if typing.isEmpty {
            for (tag, postings) in tags where counts[tag] == nil { counts[tag] = current.count(of: postings) }
        }
        // A lineup's own words are offered only for what is being typed: unprompted,
        // the most used are provider labels (`VIP`, `EXCLUSIVE`), not subjects.
        if !typing.isEmpty { for index in range(of: typing, in: words) where wordIsSuggested[index] {
            counts[Tag(.word, words[index].lowercased())] = current.count(of: wordPostings[index])
        } }
        return counts.lazy
            // A tag every remaining channel has narrows nothing.
            .filter { $0.value > 0 && $0.value < total && !selected.contains($0.key) }
            .sorted {
                ($1.value, $0.key.value, $0.key.facet.rawValue) < ($0.value, $1.key.value, $1.key.facet.rawValue)
            }
            .prefix(limit).map { Suggestion(tag: $0.key, count: $0.value) }
    }

    /// `text` as compared: compatibility-folded, without case or diacritics, split into words.
    public static func terms(_ text: String) -> [String] {
        let folded = LiveTVGuideMatcher.compatibilityFolded(text)
        let plain = folded.utf8.allSatisfy({ $0 < 0x80 }) ? folded.uppercased()
            : folded.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix).uppercased()
        return plain.split { character in
            if let ascii = character.asciiValue {
                return !((0x30...0x39).contains(ascii) || (0x41...0x5A).contains(ascii) || ascii == 0x2B || ascii == 0x26)
            }
            return !(character.isLetter || character.isNumber)
        }.map(String.init)
    }

    private static let posix = Locale(identifier: "en_US_POSIX")

    // MARK: Query

    private func bits(terms: [String], tags selected: [Tag], includingAdult: Bool) -> Bits {
        var result = includingAdult ? Bits(ones: count) : notAdult
        for tag in selected {
            result.formIntersection(Bits(count: count, positions: tag.facet == .word
                ? postings(ofWord: tag.value.uppercased()) : tags[tag] ?? []))
        }
        for term in terms {
            var matching = Bits(count: count)
            for index in range(of: term, in: words) { matching.insert(wordPostings[index]) }
            // A tag's own word, typed in full, finds the channels tagged without it.
            for entry in tagWords[range(of: term, in: tagWords.lazy.map(\.word))] where entry.word == term {
                matching.insert(tags[entry.tag] ?? [])
            }
            result.formIntersection(matching)
        }
        return result
    }

    private func postings(ofWord word: String) -> [UInt32] {
        let range = range(of: word, in: words)
        guard let first = range.first, words[first] == word else { return [] }
        return wordPostings[first]
    }

    /// The run of `sorted` that begins with `prefix`. An empty prefix is all of it.
    private func range<Words: RandomAccessCollection>(of prefix: String, in sorted: Words) -> Range<Int>
    where Words.Element == String, Words.Index == Int {
        func lowerBound(_ belongs: (String) -> Bool) -> Int {
            var low = sorted.startIndex, high = sorted.endIndex
            while low < high {
                let middle = low + (high - low) / 2
                if belongs(sorted[middle]) { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let start = lowerBound { $0 < prefix }
        return start..<lowerBound { $0 < prefix || $0.hasPrefix(prefix) }
    }
}

/// A fixed-size set of channel positions.
private struct Bits: Sendable {
    private var words: [UInt64]

    init(count: Int) { words = Array(repeating: 0, count: (count + 63) / 64) }

    init(ones count: Int) {
        words = Array(repeating: .max, count: (count + 63) / 64)
        if count % 64 != 0, !words.isEmpty { words[words.count - 1] = (1 << UInt64(count % 64)) - 1 }
    }

    init(count: Int, positions: [UInt32]) {
        self.init(count: count)
        insert(positions)
    }

    mutating func insert(_ positions: [UInt32]) {
        for position in positions { words[Int(position >> 6)] |= 1 << UInt64(position & 63) }
    }

    mutating func remove(_ positions: [UInt32]) {
        for position in positions { words[Int(position >> 6)] &= ~(1 << UInt64(position & 63)) }
    }

    mutating func formIntersection(_ other: Bits) {
        for index in words.indices { words[index] &= other.words[index] }
    }

    var count: Int { words.reduce(0) { $0 + $1.nonzeroBitCount } }

    /// How many of `positions` are in the set.
    func count(of positions: [UInt32]) -> Int {
        positions.reduce(0) { $0 + Int((words[Int($1 >> 6)] >> UInt64($1 & 63)) & 1) }
    }

    var positions: [Int] {
        var result: [Int] = []
        result.reserveCapacity(count)
        for (index, word) in words.enumerated() {
            var word = word
            while word != 0 {
                result.append(index << 6 + word.trailingZeroBitCount)
                word &= word - 1
            }
        }
        return result
    }
}
