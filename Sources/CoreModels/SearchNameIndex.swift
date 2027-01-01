import Foundation

/// Names matched by spelling and by sound, best known first. Dictation writes "robert
/// dinero" and "nurture" for "Robert De Niro" and "nature".
package struct SearchNameIndex<Value: Sendable>: Sendable {
    package struct Match: Sendable {
        package let value: Value
        package let name: String
        /// 0 is identical, 1 has nothing in common.
        package let distance: Double
    }

    private struct Entry: Sendable {
        let value: Value
        let name: String
        let words: [String]
        let letters: [UInt8]
        let sound: [UInt8]
    }

    private let entries: [Entry]
    private let byName: [String: Int]

    package init(_ values: [(name: String, value: Value)]) {
        var byName: [String: Int] = [:]
        entries = values.enumerated().map { index, item in
            let words = Self.words(item.name), key = words.joined()
            // The best known comes first and keeps a shared name.
            if byName[key] == nil { byName[key] = index }
            return Entry(value: item.value, name: item.name, words: words, letters: Array(key.utf8), sound: Self.sound(words))
        }
        self.byName = byName
    }

    package func value(named name: String) -> Value? {
        byName[Self.words(name).joined()].map { entries[$0].value }
    }

    package var count: Int { entries.count }

    package func first(_ count: Int) -> [Value] { entries.prefix(count).map(\.value) }

    /// Names with a word starting as typed. Names starting that way lead.
    package func completions(of text: String, limit: Int) -> [Value] {
        let typed = Self.words(text)
        guard !typed.isEmpty else { return [] }
        var leading: [Value] = [], inside: [Value] = []
        for entry in entries where leading.count < limit {
            switch Self.position(of: typed, in: entry.words) {
            case 0: leading.append(entry.value)
            case .some where inside.count < limit: inside.append(entry.value)
            default: break
            }
        }
        return Array((leading + inside).prefix(limit))
    }

    /// Closest first. Equally close names keep their order.
    package func nearest(to name: String, limit: Int) -> [Match] {
        let words = Self.words(name)
        let letters = Array(words.joined().utf8), sound = Self.sound(words)
        guard letters.count >= 2 else { return [] }
        var found: [(index: Int, distance: Double)] = []
        for (index, entry) in entries.enumerated() {
            var distance: Double
            if words.count == 2, entry.words.count == 2, words[1] == entry.words[1], words[0].count >= 3,
               entry.words[0].hasPrefix(words[0]) {
                distance = 0.05 // "chris nolan"
            } else if abs(entry.letters.count - letters.count) <= 4 {
                distance = (Self.distance(letters, entry.letters) + Self.distance(sound, entry.sound)) / 2
            } else {
                continue
            }
            if entry.letters == letters { distance = 0 }
            guard found.count < limit || distance < found[found.count - 1].distance else { continue }
            found.insert((index, distance), at: found.firstIndex { distance < $0.distance } ?? found.count)
            if found.count > limit { found.removeLast() }
        }
        return found.map { Match(value: entries[$0.index].value, name: entries[$0.index].name, distance: $0.distance) }
    }

    /// Where typed words begin, when each matches and the last may be unfinished.
    package static func position(of typed: [String], in words: [String]) -> Int? {
        guard let last = typed.last, words.count >= typed.count else { return nil }
        return (0...(words.count - typed.count)).first { start in
            words[start + typed.count - 1].hasPrefix(last)
                && zip(typed.dropLast(), words[start...]).allSatisfy { $0 == $1 }
        }
    }

    package static func words(_ name: String) -> [String] {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { $0.isWhitespace || $0 == "-" }
            .map { $0.filter { $0.isASCII && ($0.isLetter || $0.isNumber) } }.filter { !$0.isEmpty }
    }

    /// Edit distance as a share of the longer word.
    private static func distance(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 1 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let substituted = diagonal + (a[i - 1] == b[j - 1] ? 0 : 1)
                diagonal = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, substituted)
            }
        }
        return Double(row[b.count]) / Double(max(a.count, b.count))
    }

    /// Consonants as they sound, with every run of vowels the same.
    private static func sound(_ words: [String]) -> [UInt8] {
        words.flatMap { word -> [UInt8] in
            var text = word
            for (spelled, heard) in [("sch", "sk"), ("tch", "ch"), ("ph", "f"), ("ck", "k"), ("gh", ""), ("kn", "n"), ("wr", "r"),
                                     ("x", "ks"), ("q", "k"), ("z", "s"), ("v", "f"), ("dg", "j"), ("ce", "se"), ("ci", "si"), ("cy", "si"),
                                     ("ch", "#"), ("c", "k"), ("y", "i"), ("w", "u")] {
                text = text.replacingOccurrences(of: spelled, with: heard)
            }
            var result: [UInt8] = []
            for (index, letter) in text.utf8.enumerated() where index == 0 || letter != UInt8(ascii: "h") {
                let heard = "aeiou".utf8.contains(letter) ? UInt8(ascii: "a") : letter
                if result.last != heard { result.append(heard) }
            }
            if result.count > 1, result.last == UInt8(ascii: "a") { result.removeLast() }
            return result
        }
    }
}
