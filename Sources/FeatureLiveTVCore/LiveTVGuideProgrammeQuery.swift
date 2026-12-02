import Foundation

/// Programme-only reading of a submitted request. The combined resolver can handle
/// channel tags and filter selections before calling the programme lookup.
struct LiveTVGuideProgrammeQuery: Equatable {
    let text: String
    let time: LiveTVGuideSearchTime?

    static func readings(_ request: String, now: Date, calendar: Calendar) -> [Self] {
        let normalized = String(request.prefix(2_048)).replacingOccurrences(of: "’", with: "'")
            .replacing(#/\b[Jj]ay's\b/#, with: "Jays")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: .init(charactersIn: " ?!."))
        guard !normalized.isEmpty else { return [] }

        var subject = normalized
        let question = subject.lowercased().hasPrefix("when ")
        if question {
            for prefix in ["when does ", "when will ", "when do ", "when is ", "when are "]
                where subject.lowercased().hasPrefix(prefix) {
                subject = String(subject.dropFirst(prefix.count))
                break
            }
            // In an unqualified question, “playing” means now and upcoming, not just now.
            for ending in [" playing", " on", " air"] where subject.lowercased().hasSuffix(ending) {
                subject = String(subject.dropLast(ending.count))
                break
            }
        } else if subject.lowercased().hasPrefix("search for ") {
            subject = String(subject.dropFirst("search for ".count))
        }

        let words = subject.split(separator: " ")
        guard !words.isEmpty else { return [] }
        let literal = Self(text: subject, time: nil)
        var result = [literal]
        let maxClauseWords = min(words.count - 1, 10)
        guard maxClauseWords > 0 else { return result }

        // Longest matching edge first so “tomorrow at 8 pm” isn't split into two searches.
        for suffix in [true, false] {
            for count in stride(from: maxClauseWords, through: 1, by: -1) {
                let clause = (suffix ? words.suffix(count) : words.prefix(count)).joined(separator: " ")
                if question && clause.lowercased() == "playing" { continue }
                guard let time = LiveTVGuideSearchTime.parse(clause, now: now, calendar: calendar) else { continue }
                var rest = Array(suffix ? words.dropLast(count) : words.dropFirst(count))
                if question {
                    if rest.first?.lowercased() == "the" { rest.removeFirst() }
                    if let last = rest.last?.lowercased(),
                       ["play", "playing", "air", "on", "game", "fight", "match", "event"].contains(last) {
                        rest.removeLast()
                    }
                }
                if !rest.isEmpty {
                    result.append(.init(text: rest.joined(separator: " "), time: time))
                    break
                }
            }
        }
        // The article belongs to the question here, not the clause (“the next Blue Jays game”).
        if question, words.count > 2, words[0].lowercased() == "the", words[1].lowercased() == "next",
           let time = LiveTVGuideSearchTime.parse("next", now: now, calendar: calendar) {
            var rest = Array(words.dropFirst(2))
            if rest.count > 1, let last = rest.last?.lowercased(), ["game", "fight", "match", "event"].contains(last) {
                rest.removeLast()
            }
            result.append(.init(text: rest.joined(separator: " "), time: time))
        }
        return result
    }

    func range(now: Date) -> DateInterval {
        switch time {
        case .instant(let date):
            // The exact instant predicate is applied before the limit. This interval
            // is only for sources that load schedule candidates by overlap.
            return .init(start: date, duration: 1)
        case .overlap(let range): return range
        case .future(let date, _): return .init(start: date, duration: 28 * 86_400)
        case nil: return .init(start: now, duration: 28 * 86_400)
        }
    }
}
