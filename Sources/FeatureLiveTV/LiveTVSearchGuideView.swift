import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// How a guide cell for a programme the search names is marked: a brighter fill and a bright edge at rest. Focus draws the
/// guide's ordinary white card over it.
struct PrototypeSearchGuideMark: View {
    static let extraFillOpacity: CGFloat = 0.12
    static let rimOpacity: CGFloat = 0.85
    static let rimWidth: CGFloat = 2.5
    @Environment(\.isFocused) private var focused

    var body: some View {
        RoundedRectangle(cornerRadius: PrototypeLayout.programRadius, style: .continuous)
            .strokeBorder(Color.white.opacity(Self.rimOpacity), lineWidth: Self.rimWidth)
            .background {
                RoundedRectangle(cornerRadius: PrototypeLayout.programRadius, style: .continuous)
                    .fill(Color.white.opacity(Self.extraFillOpacity))
            }
            .opacity(focused ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Above a search's guide: what it lists ("Smurfs · Now to 11:00 PM", how many channels air it) and the time it covers.
struct PrototypeSearchGuideHeader: View {
    let guide: LiveTVSearchGuide?
    let subject: String
    @Binding var window: LiveTVSearchWindow
    let now: Date
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PrototypeLayout.gap) {
            Picker("When", selection: $window) {
                // A time said in the search ("in the next 2 hours") that is not one of the choices is offered too.
                let choices = LiveTVSearchWindow.choices.contains(window)
                    ? LiveTVSearchWindow.choices : LiveTVSearchWindow.choices + [window]
                ForEach(choices, id: \.self) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 760, alignment: .leading)
            .accessibilityIdentifier("live-tv-search-window")
            summary
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .accessibilityIdentifier("live-tv-search-guide-summary")
        }
    }

    @ViewBuilder
    private var summary: some View {
        let span = window.interval(at: now)
        if let guide, guide.isComplete {
            if guide.channelIDs.isEmpty {
                Text("Nothing named \u{201C}\(subject)\u{201D} airs \(window.span(span))")
            } else {
                Text("\(guide.channelIDs.count) channels air \u{201C}\(subject)\u{201D} \(window.span(span))")
            }
        } else {
            Text("Finding \u{201C}\(subject)\u{201D} in the guide")
        }
    }
}

extension LiveTVSearchPhrase {
    /// What `text` searches for, as the viewer wrote it ("Smurfs", not the folded "smurfs"); the folded name when the
    /// words were reworded beyond finding.
    static func subject(of text: String) -> String {
        let name = LiveTVSearchPhrase(text).name
        guard !name.isEmpty,
              let range = text.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) else { return name }
        return String(text[range])
    }
}

extension LiveTVSearchWindow {
    /// The window's choice on the search page.
    var title: LocalizedStringResource {
        switch self {
        case .now: "Now"
        case let .hours(count): "Next \(count) hours"
        case .tonight: "Tonight"
        case .today: "Today"
        case .anyTime: "Any time"
        }
    }

    /// When the guide's matches air, for the summary: "now", "until 11:00 PM", "tonight", "in the retained guide".
    func span(_ span: DateInterval) -> Text {
        switch self {
        case .now: Text("now", comment: "Search guide summary: a programme airs now.")
        case .hours, .today:
            Text("until \(span.end, format: .dateTime.hour().minute())", comment: "Search guide summary: airs before a time.")
        case .tonight: Text("tonight", comment: "Search guide summary: a programme airs tonight.")
        case .anyTime: Text("in the guide", comment: "Search guide summary: a programme airs at some time in the guide.")
        }
    }
}

/// Keeps `model`'s search guide (`LiveTVSearchGuide`) answering `query` within `window` while the view is shown: the
/// programme search runs again as the catalogue, the guide and the clock change, so a channel leaves when its airing ends
/// and joins when one comes into the window. An empty query leaves the ordinary guide.
struct PrototypeSearchGuideUpdates: ViewModifier {
    let model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    let query: String
    let window: LiveTVSearchWindow

    func body(content: Content) -> some View {
        let request = Request(
            programs: LiveTVProgramSearchView.request(query: query, model: model, imports: imports), window: window)
        content
            .task(id: request) { await update(request) }
            .onDisappear { model.setSearchGuide(nil) }
    }

    private struct Request: Hashable {
        let programs: LiveTVProgramSearchRequest
        let window: LiveTVSearchWindow

        func answers(_ guide: LiveTVSearchGuide?) -> Bool {
            guard let guide else { return false }
            return guide.query == programs.query && guide.window == window
        }
    }

    @MainActor
    private func update(_ request: Request) async {
        let query = request.programs.query
        guard !LiveTVSearchPhrase(query).readings.isEmpty else {
            model.setSearchGuide(nil)
            return
        }
        let interval = window.interval(at: model.now)
        // A refresh for the same words and window keeps the guide (and focus) in place and waits a moment, so a burst of
        // catalogue changes searches once. New words or another window show the search as pending at once.
        let refreshing = request.answers(model.searchGuide)
        if !refreshing {
            model.setSearchGuide(LiveTVSearchGuide(pending: query, window: window, interval: interval))
        }
        guard !request.programs.channelIDs.isEmpty else {
            model.setSearchGuide(LiveTVSearchGuide(programs: [], query: query, window: window, interval: interval, now: model.now))
            return
        }
        do {
            if refreshing { try await Task.sleep(for: .milliseconds(500)) }
            let programs = try await imports.searchPrograms(
                query: query, range: interval, limit: 500,
                allowedChannelIDs: request.programs.channelIDs, catalog: model)
            try Task.checkCancellation()
            let available = programs.filter { imports.isProgramSearchResultAvailable($0, catalog: model) }
            model.setSearchGuide(LiveTVSearchGuide(
                programs: available, query: query, window: window, interval: interval, now: model.now))
        } catch {
            guard !Task.isCancelled, !refreshing else { return }
            // The guide shows the channels whose name matches; the summary says nothing was found to air.
            model.setSearchGuide(LiveTVSearchGuide(programs: [], query: query, window: window, interval: interval, now: model.now))
        }
    }
}

extension View {
    func searchGuideUpdates(
        model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel, query: String, window: LiveTVSearchWindow
    ) -> some View {
        modifier(PrototypeSearchGuideUpdates(model: model, imports: imports, query: query, window: window))
    }
}
