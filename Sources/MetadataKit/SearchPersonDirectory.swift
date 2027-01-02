import CoreModels
import Foundation

/// Well-known people. TMDb finds nobody for "robert dinero" or "scarlet johansen",
/// which is how dictation writes them. Rebuilt by tools/tmdb-people-snapshot.py.
struct SearchPersonDirectory: Sendable {
    struct Person: Hashable, Sendable {
        let name: String
        let tmdbID: Int
        let isDirector: Bool
        let isWriter: Bool

        init(name: String, tmdbID: Int, isDirector: Bool = false, isWriter: Bool = false) {
            self.name = name
            self.tmdbID = tmdbID
            self.isDirector = isDirector
            self.isWriter = isWriter
        }

        var filter: MediaSearchFilters.Person {
            let role: MediaSearchFilters.Person.Role = isDirector ? .director : (isWriter ? .writer : .cast)
            return .init(tmdbID: tmdbID, name: name, role: role)
        }
    }

    static let shared = SearchPersonDirectory(Bundle.module.searchNames("tmdb-people"))

    let index: SearchNameIndex<Person>

    init(_ lines: [[Substring]]) {
        index = SearchNameIndex(lines.compactMap { fields in
            guard fields.count >= 2, let id = Int(fields[1]) else { return nil }
            let person = Person(name: String(fields[0]), tmdbID: id, isDirector: fields.count > 2)
            return (person.name, person)
        })
    }

    func person(named name: String) -> Person? {
        index.value(named: Self.nicknames[Self.key(name)] ?? name)
    }

    /// The one clear match for a misspelled or misheard name. `strict` is for words that
    /// may not be a name at all.
    func closest(to name: String, strict: Bool) -> Person? {
        guard Self.key(name).count >= 5 else { return nil }
        return index.clearMatch(for: name, within: strict ? 0.1 : 0.225)
    }

    static func key(_ name: String) -> String { SearchNameIndex<Person>.words(name).joined() }

    private static let nicknames = ["therock": "Dwayne Johnson"]
}

/// Topics worth suggesting. Rebuilt by tools/tmdb-topics-snapshot.py.
enum SearchTopicDirectory {
    static let shared = SearchNameIndex<MediaSearchChoice.Topic>(Bundle.module.searchNames("tmdb-topics").compactMap { fields in
        guard fields.count == 2 else { return nil }
        let name = String(fields[0])
        return (name, .init(keywordIDs: Set(fields[1].split(separator: ",").compactMap { Int($0) }), name: name))
    })
}

extension SearchNameIndex {
    /// Two similar names are a guess, and a wrong one is worse than none.
    func clearMatch(for name: String, within limit: Double) -> Value? {
        let matches = nearest(to: name, limit: 2)
        guard let best = matches.first, best.distance <= limit,
              matches.count < 2 || matches[1].distance - best.distance >= 0.07 else { return nil }
        return best.value
    }
}

private extension Bundle {
    func searchNames(_ resource: String) -> [[Substring]] {
        let text = url(forResource: resource, withExtension: "tsv").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        assert(text != nil, "\(resource).tsv is missing from MetadataKit")
        return (text ?? "").split(separator: "\n").map { $0.split(separator: "\t") }
    }
}
