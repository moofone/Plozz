import Foundation

/// Finds the low-grade copies (SD `.avi` files, camcorder recordings) of titles a listing also offers in another copy,
/// so an import can leave them out. Titles are matched by TMDB id; a low-grade copy that is the title's only copy is
/// kept. The other copies' ids are held as a compact array (four bytes each) because a listing can name 165,000
/// movies.
struct IPTVCopySupersession {
    private var others: [UInt32] = []
    private var lowGrade: [(id: String, tmdb: UInt32)] = []

    mutating func add(_ entry: IPTVRecord, isLowGrade: Bool) {
        guard let tmdb = entry.item.providerIDs["tmdb"].flatMap(UInt32.init), tmdb > 0 else { return }
        if isLowGrade { lowGrade.append((entry.item.id, tmdb)) } else { others.append(tmdb) }
    }

    /// The ids of low-grade copies whose title has another copy.
    mutating func superseded() -> [String] {
        guard !lowGrade.isEmpty, !others.isEmpty else { return [] }
        others.sort()
        return lowGrade.filter { contains($0.tmdb) }.map(\.id)
    }

    private func contains(_ tmdb: UInt32) -> Bool {
        var low = 0, high = others.count
        while low < high {
            let middle = (low + high) / 2
            if others[middle] < tmdb { low = middle + 1 } else { high = middle }
        }
        return low < others.count && others[low] == tmdb
    }
}
