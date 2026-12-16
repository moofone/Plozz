import Foundation

extension LiveTVPrototypeProgram {
    /// The guide's order: by start, then id.
    static func guideOrder(_ lhs: LiveTVPrototypeProgram, _ rhs: LiveTVPrototypeProgram) -> Bool {
        lhs.start == rhs.start ? lhs.id < rhs.id : lhs.start < rhs.start
    }

    /// `programs` with the listings of the `replaced` channels inside `from..<to` swapped for `incoming`, in guide order,
    /// one airing per id (an incoming airing wins). Nil when that changes nothing.
    ///
    /// A server guide arrives a few channels at a time, so this runs once per batch over the whole saved guide: it keeps
    /// the saved order and merges the batch in, instead of rebuilding and re-sorting every airing on the main actor.
    static func mergingGuide(
        _ programs: [LiveTVPrototypeProgram],
        incoming: [LiveTVPrototypeProgram],
        replacing replaced: Set<String>,
        from: Date,
        to: Date
    ) -> [LiveTVPrototypeProgram]? {
        var latest: [String: LiveTVPrototypeProgram] = [:]
        latest.reserveCapacity(incoming.count)
        for program in incoming { latest[program.id] = program }
        let added = latest.values.sorted(by: guideOrder)

        var kept: [LiveTVPrototypeProgram] = []
        kept.reserveCapacity(programs.count + added.count)
        var removed: [LiveTVPrototypeProgram] = []
        var isOrdered = true
        for (index, program) in programs.enumerated() {
            if index > 0, !guideOrder(programs[index - 1], program) { isOrdered = false }
            let inWindow = replaced.contains(program.channelID) && program.end > from && program.start < to
            if inWindow || latest[program.id] != nil {
                removed.append(program)
            } else {
                kept.append(program)
            }
        }
        if isOrdered, removed == added { return nil }
        guard isOrdered else { return (kept + added).sorted(by: guideOrder) }

        var merged: [LiveTVPrototypeProgram] = []
        merged.reserveCapacity(kept.count + added.count)
        var keptIndex = 0
        var addedIndex = 0
        while keptIndex < kept.count, addedIndex < added.count {
            if guideOrder(added[addedIndex], kept[keptIndex]) {
                merged.append(added[addedIndex]); addedIndex += 1
            } else {
                merged.append(kept[keptIndex]); keptIndex += 1
            }
        }
        merged.append(contentsOf: kept[keptIndex...])
        merged.append(contentsOf: added[addedIndex...])
        return merged
    }
}
