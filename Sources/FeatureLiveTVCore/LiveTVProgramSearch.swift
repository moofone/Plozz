import Foundation

struct LiveTVProgramSearchMatcher: Sendable {
    let tokens: [String]

    init(_ query: String) {
        tokens = Self.words(String(query.prefix(2_048))).prefix(12).map { String($0.prefix(128)) }
    }

    func matches(_ title: String) -> Bool {
        guard !tokens.isEmpty else { return false }
        let words = Self.words(title)
        return tokens.allSatisfy { token in words.contains { $0.hasPrefix(token) } }
    }

    /// Every query token must match, but tokens need not occur in the same field.
    /// Stop at the title or subtitle when they already account for the whole query.
    func matches(_ program: LiveTVPrototypeProgram, namesOnly: Bool = false) -> Bool {
        guard !tokens.isEmpty else { return false }
        var remaining = tokens
        func consume(_ field: String?) -> Bool {
            guard let field, !field.isEmpty else { return false }
            let words = Self.words(field)
            remaining.removeAll { token in words.contains { $0.hasPrefix(token) } }
            return remaining.isEmpty
        }

        if consume(program.title) || consume(program.subtitle) { return true }
        guard !namesOnly, let details = program.details else { return false }
        if consume(details.episode) || consume(details.rating) { return true }
        for category in details.categories where consume(category) { return true }
        for language in details.languages where consume(language) { return true }
        return consume(details.description)
    }

    @concurrent
    func searchLoadedPrograms(
        _ loaded: [[LiveTVPrototypeProgram]],
        guides: [(source: String, programs: [LiveTVPrototypeProgram])],
        selectedSourceByChannel: [String: String],
        allowedChannelIDs: Set<String>,
        range: DateInterval,
        time: LiveTVGuideSearchTime,
        namesOnly: Bool,
        limit: Int
    ) async throws -> LiveTVProgramSearchResults {
        var results = LiveTVProgramSearchResults(limit: limit)
        func collect(_ programs: [LiveTVPrototypeProgram], source: String? = nil) throws {
            for program in programs {
                try Task.checkCancellation()
                guard allowedChannelIDs.contains(program.channelID),
                      program.start < range.end, program.end > range.start,
                      source == nil || selectedSourceByChannel[program.channelID] == source,
                      time.includes(start: program.start, end: program.end),
                      matches(program, namesOnly: namesOnly) else { continue }
                results.insert(program)
            }
        }
        for programs in loaded { try collect(programs) }
        for (source, programs) in guides { try collect(programs, source: source) }
        return results
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// Bounded merge for already-cached native programmes; never sort/materialize a
/// second full catalogue on the main actor just to display the first 100 matches.
struct LiveTVProgramSearchResults: Sendable {
    private let limit: Int
    private var heap: [LiveTVPrototypeProgram] = []
    private var ids: Set<String> = []

    init(limit: Int) { self.limit = min(max(0, limit), 500) }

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
