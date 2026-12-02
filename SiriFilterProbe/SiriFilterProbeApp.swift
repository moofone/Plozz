import AppIntents
import Foundation
import SwiftUI

/// Synthetic saved filters and listings, isolated from the installed Plozz app.
@MainActor @Observable
final class FilterProbe {
    static let shared = FilterProbe()
    static let forward = "Load Kids French filter"
    static let reverse = "Load French Kids favourite filter"

    enum Tag: String, Hashable, Sendable {
        case kids, french, sports
    }

    struct SavedFilter: Identifiable {
        let id: String
        let name: String
        let tags: Set<Tag>
    }

    let filters = [
        SavedFilter(id: "french-kids", name: "Kids · French", tags: [.kids, .french]),
        SavedFilter(id: "sports", name: "Sports", tags: [.sports])
    ]
    private(set) var selectedID: String?
    private(set) var receipt = "No request received"
    private(set) var smokeSummary: String?
    private(set) var listings: [ProbeGuideCache.Result] = []
    private let guide = ProbeGuideCache()
    private var requestID = UUID()

    private init() {}

    func prepareGuide() async {
        do { _ = try await guide.prepare() }
        catch { if receipt == "No request received" { receipt = "Could not open the demo guide" } }
    }

    var selectedName: String {
        filters.first { $0.id == selectedID }?.name ?? "My Channels"
    }

    func reset() {
        requestID = UUID()
        selectedID = nil
        listings = []
        receipt = "No request received"
    }

    func submit(_ request: String, via route: String) async {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.lowercased() }
        guard !words.isEmpty else { return }
        if words.first == "load" || words.last == "filter" || words.allSatisfy({ Tag(rawValue: $0) != nil }) {
            load(text, via: route)
            return
        }
        let id = UUID()
        requestID = id
        listings = []
        receipt = "\(route) · Searching the saved guide…"
        let tags = filters.first { $0.id == selectedID }?.tags ?? []
        let onNow = ["whats on now", "what s on now", "what is on now", "on now", "whats playing", "what s playing", "what is playing"]
            .contains(words.joined(separator: " "))
        do {
            let results = try await guide.lookup(onNow ? .onNow : .title(text), tags: tags)
            guard requestID == id, !Task.isCancelled else { return }
            listings = results
            let result = results.isEmpty ? "No matches in the saved guide" : "\(results.count) from the saved guide"
            receipt = "\(route) · \(result)\n\(text)"
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            receipt = "\(route) · Could not read the saved guide"
        }
    }

    @discardableResult
    func load(_ request: String, via route: String) -> Bool {
        requestID = UUID()
        listings = []
        var words = request.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.lowercased() }
        if words.first == "load" { words.removeFirst() }
        if words.last == "filter" {
            words.removeLast()
            if words.last == "favorite" || words.last == "favourite" { words.removeLast() }
        }

        let tags = Set(words.compactMap(Tag.init(rawValue:)))
        let match = words.allSatisfy { Tag(rawValue: $0) != nil }
            ? filters.first { $0.tags == tags }
            : nil
        if let match { selectedID = match.id }
        let action = match.map { "Loaded " + $0.name } ?? "No saved filter matched"
        receipt = "\(route) · \(action)\n\(request)"
        return match != nil
    }

    #if targetEnvironment(simulator)
    func runSmokeCheck() async throws {
        reset()
        _ = try await SearchFilterProbeIntent(Self.forward).perform()
        let forward = selectedID == "french-kids" && receipt.hasPrefix("Search intent · Loaded")

        reset()
        _ = try await SearchFilterProbeIntent(Self.reverse).perform()
        let reverse = selectedID == "french-kids" && receipt.hasPrefix("Search intent · Loaded")

        _ = try await SearchFilterProbeIntent("Load Kids French Purple filter").perform()
        let rejectsUnknown = selectedID == "french-kids" && receipt.hasPrefix("Search intent · No saved")

        _ = try await SearchFilterProbeIntent("Load French filter").perform()
        let rejectsUnsaved = selectedID == "french-kids" && receipt.hasPrefix("Search intent · No saved")

        reset()
        _ = try await LoadFilterProbeIntent().perform()
        let shortcutControl = selectedID == "french-kids" && receipt.hasPrefix("App Shortcut intent · Loaded")

        let passed = forward && reverse && rejectsUnknown && rejectsUnsaved && shortcutControl
        let result = "\(passed ? "PASS" : "FAIL") forward=\(forward) reverse=\(reverse) unknown=\(rejectsUnknown) unsaved=\(rejectsUnsaved) shortcut=\(shortcutControl)"
        smokeSummary = result
        let url = URL.cachesDirectory.appending(path: "siri-filter-smoke.txt")
        try result.write(to: url, atomically: true, encoding: .utf8)
    }

    func runGuideSmokeCheck() async throws {
        let reopened = try await guide.prepare()
        reset()
        _ = try await SearchFilterProbeIntent("Star Tr").perform()
        let title = listings.map(\.program.title) == ["Star Trek"] && listings.first?.channelName == "Orbit TV"
        _ = try await SearchFilterProbeIntent("What's on now?").perform()
        let now = Set(listings.map(\.program.title)) == ["Diamond Tonight", "Space Pals"]
        _ = try await SearchFilterProbeIntent("Missing Needle").perform()
        let missing = listings.isEmpty && receipt.contains("No matches")
        _ = try await SearchFilterProbeIntent(Self.reverse).perform()
        _ = try await SearchFilterProbeIntent("Space").perform()
        let scopedTitle = listings.map(\.program.title) == ["Space Pals"]
        _ = try await SearchFilterProbeIntent("What's on now?").perform()
        let scopedNow = listings.map(\.program.title) == ["Space Pals"] && listings.first?.channelName == "Mini Télé"
        let passed = title && now && missing && scopedTitle && scopedNow
        let result = "\(passed ? "PASS" : "FAIL") reopened=\(reopened) title=\(title) now=\(now) missing=\(missing) scopedTitle=\(scopedTitle) scopedNow=\(scopedNow)"
        smokeSummary = result
        try result.write(to: URL.cachesDirectory.appending(path: "siri-guide-smoke.txt"), atomically: true, encoding: .utf8)
    }
    #endif
}

struct SearchFilterProbeIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search the Saved Guide or Load a Filter"
    static let searchScopes: [StringSearchScope] = [.general]

    @Parameter(title: "Guide Query or Filter Tags")
    var criteria: StringSearchCriteria

    init() {}

    init(_ term: String) {
        criteria = .init(term: term)
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await FilterProbe.shared.submit(criteria.term, via: "Search intent")
        return .result()
    }
}

/// Fixed shortcut is a routing control, independent of system free-text search.
struct LoadFilterProbeIntent: AppIntent {
    static let title: LocalizedStringResource = "Load Kids French Filter"
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        FilterProbe.shared.load(FilterProbe.forward, via: "App Shortcut intent")
        return .result()
    }
}

struct FilterProbeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LoadFilterProbeIntent(),
            phrases: ["Load Kids French filter in \(.applicationName)"],
            shortTitle: "Load Kids French Filter",
            systemImageName: "line.3.horizontal.decrease"
        )
    }
}

@main
struct SiriFilterProbeApp: App {
    var body: some Scene {
        WindowGroup {
            ProbeGuide()
        }
    }
}

private struct ProbeGuide: View {
    private let probe = FilterProbe.shared
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Live TV · Filter Probe").font(.title)
            Text("Selected: \(probe.selectedName)").font(.headline)
            Text(probe.receipt).font(.body)
            Button("Reset to My Channels") {
                probe.reset()
            }
            TextField("Programme title, what's on now, or filter tags", text: $query)
                .onSubmit {
                    let request = query
                    query = ""
                    Task { await probe.submit(request, via: "Search field") }
                }
            Text(ProbeGuideCache.clockLabel).font(.caption)
            if let result = probe.smokeSummary {
                Text(result).font(.caption)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(probe.listings) { row in
                        Text("\(row.program.title) · \(row.channelName) · \(row.program.start.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(70)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .task {
            #if targetEnvironment(simulator)
            do {
                if ProcessInfo.processInfo.arguments.contains("--smoke-filter-intents") {
                    try await probe.runSmokeCheck()
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--smoke-guide") {
                    try await probe.runGuideSmokeCheck()
                    return
                }
            } catch {
                let guide = ProcessInfo.processInfo.arguments.contains("--smoke-guide")
                let path = guide ? "siri-guide-smoke.txt" : "siri-filter-smoke.txt"
                try? "FAIL \(error)".write(to: URL.cachesDirectory.appending(path: path), atomically: true, encoding: .utf8)
                return
            }
            #endif
            await probe.prepareGuide()
        }
    }
}
