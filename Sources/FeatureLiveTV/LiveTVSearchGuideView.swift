import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// How a search guide shows its answer: the cells of the programmes it names are a little brighter with white titles, and
/// everything else recedes (other programmes to near-glass with faint titles, every channel logo dimmed). No edges or glow:
/// contrast carries it. Focus draws the guide's ordinary white card over any cell.
struct PrototypeSearchGuideMark: View {
    static let extraFillOpacity: CGFloat = 0.1
    static let recededFillOpacity: CGFloat = 0.035
    static let recededInkOpacity: CGFloat = 0.28
    static let recededLogoOpacity: CGFloat = 0.3
    @Environment(\.isFocused) private var focused

    var body: some View {
        RoundedRectangle(cornerRadius: PrototypeLayout.programRadius, style: .continuous)
            .fill(Color.white.opacity(Self.extraFillOpacity))
            .opacity(focused ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#if os(tvOS)
/// One of the search page's choices (what it looks in, or when) as a small glass capsule naming the current choice, with a
/// chevron: Select opens the system menu of choices. Moving focus over it changes nothing.
struct PrototypeSearchMenu<Value: Hashable>: View {
    let items: [(value: Value, title: LocalizedStringResource)]
    @Binding var selection: Value
    var accessibilityIdentifier: String

    static var height: CGFloat { 56 }
    private static var fontSize: CGFloat { 22 }

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                ForEach(items, id: \.value) { item in Text(item.title).tag(item.value) }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 12) {
                Text(items.first { $0.value == selection }?.title ?? "")
                    .font(.system(size: Self.fontSize, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 20, weight: .bold))
                    .opacity(0.55)
            }
            .padding(.horizontal, 22)
            .frame(height: Self.height)
        }
        .menuStyle(.button)
        .buttonStyle(CapsuleStyle())
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private struct CapsuleStyle: ButtonStyle {
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(isFocused ? Color(red: 0.043, green: 0.043, blue: 0.051) : Color.white)
                .background {
                    if isFocused {
                        Capsule().fill(Color(red: 0.961, green: 0.961, blue: 0.969))
                    } else {
                        Color.clear.liveTVGlassSurface(cornerRadius: PrototypeSearchMenu.height / 2, tinted: false)
                    }
                }
                .scaleEffect(isFocused && !reduceMotion ? 1.04 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
        }
    }
}
#endif

/// Under the search's choices: the time it covers (Now, Next 3 hours, Tonight, Any time) and what it found
/// ("12 channels air “news” until 8:23 PM"). The summary waits for words to search.
struct PrototypeSearchGuideHeader: View {
    let guide: LiveTVSearchGuide?
    /// The channels listed as airing a match (`LiveTVPrototypeModel.searchGuideAiringCount`): the guide's, less those the viewer
    /// hides, with the 24/7 channels it names.
    var airingCount: Int? = nil
    let subject: String
    @Binding var window: LiveTVSearchWindow
    let now: Date
    /// Channels has no time to choose.
    var showsWindow = true
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            #if os(tvOS)
            // A time said in the search ("in the next 2 hours") that is not one of the choices is offered too.
            let choices = LiveTVSearchWindow.choices.contains(window)
                ? LiveTVSearchWindow.choices : LiveTVSearchWindow.choices + [window]
            if showsWindow {
                PrototypeSearchMenu(
                    items: choices.map { (value: $0, title: $0.title) }, selection: $window,
                    accessibilityIdentifier: "live-tv-search-window")
            }
            #else
            if showsWindow {
                PrototypeSearchWindowMenu(window: $window)
            }
            #endif
            PrototypeSearchGuideSummary(
                guide: guide, airingCount: airingCount, subject: subject, window: window, now: now
            )
                #if os(tvOS)
                .font(.system(size: 21))
                .lineLimit(1)
                .padding(.leading, 14)
                #else
                .font(.subheadline)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                #endif
                .foregroundStyle(palette.secondaryText)
                .accessibilityIdentifier("live-tv-search-guide-summary")
        }
    }
}

#if os(iOS)
/// The time the search covers, as the system menu of choices (a time said in the words that is not one of them is offered too).
struct PrototypeSearchWindowMenu: View {
    @Binding var window: LiveTVSearchWindow

    var body: some View {
        let choices = LiveTVSearchWindow.choices.contains(window)
            ? LiveTVSearchWindow.choices : LiveTVSearchWindow.choices + [window]
        Menu {
            Picker(selection: $window) {
                ForEach(choices, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Time")
            }
            .pickerStyle(.inline)
        } label: {
            Label {
                Text(window.title)
            } icon: {
                Image(systemName: "clock")
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .accessibilityIdentifier("live-tv-search-window")
    }
}
#endif

/// What the open search found in `window` ("12 channels air “news” until 8:23 PM"), or nothing until there are words.
struct PrototypeSearchGuideSummary: View {
    let guide: LiveTVSearchGuide?
    var airingCount: Int? = nil
    let subject: String
    let window: LiveTVSearchWindow
    let now: Date

    var body: some View {
        let span = window.interval(at: now)
        if subject.isEmpty {
            EmptyView()
        } else if let guide, guide.isComplete {
            let count = airingCount ?? guide.channelIDs.count
            if count == 0 {
                Text("Nothing named \u{201C}\(subject)\u{201D} airs \(window.span(span))")
            } else {
                Text("\(count) channels air \u{201C}\(subject)\u{201D} \(window.span(span))")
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
    /// All lists the channels whose name matches after those airing a match; Programs leaves them out.
    var includesNamedChannels = true

    func body(content: Content) -> some View {
        let request = Request(
            programs: LiveTVProgramSearchView.request(query: query, model: model, imports: imports), window: window,
            includesNamedChannels: includesNamedChannels)
        content
            .task(id: request) { await update(request) }
            .onDisappear { model.setSearchGuide(nil) }
    }

    private struct Request: Hashable {
        let programs: LiveTVProgramSearchRequest
        let window: LiveTVSearchWindow
        let includesNamedChannels: Bool

        /// `guide` is the answer found for these words in this window (not one still being found).
        func answers(_ guide: LiveTVSearchGuide?) -> Bool {
            guard let guide, guide.isComplete else { return false }
            return guide.query == programs.query && guide.window == window
        }
    }

    /// The rows appear once, with the answer: a search still running lists no channels, not those named by the words so far.
    private func scoped(_ guide: LiveTVSearchGuide) -> LiveTVSearchGuide {
        var guide = guide
        guide.includesNamedChannels = includesNamedChannels
        guide.namedChannelIDs = includesNamedChannels && guide.isComplete ? model.visibleChannels.map(\.id) : []
        return guide
    }

    @MainActor
    private func update(_ request: Request) async {
        let query = request.programs.query
        guard !LiveTVSearchPhrase(query).readings.isEmpty else {
            model.setSearchGuide(nil)
            return
        }
        let interval = window.interval(at: model.now)
        // All and Programs differ only in the channels named by the words: the answer on screen is listed again at once.
        if let current = model.searchGuide, request.answers(current),
           current.includesNamedChannels != request.includesNamedChannels {
            model.setSearchGuide(scoped(current))
            return
        }
        // A refresh for the same words and window keeps the guide (and focus) in place and waits a moment, so a burst of
        // catalogue changes searches once. New words or another window show the search as pending at once.
        let refreshing = request.answers(model.searchGuide)
        // While an answer is on screen, new words or another window keep it until theirs lands (after a short pause, so
        // typing searches once): the rows never pass through a half-built list. Until the first answer the search shows
        // as pending, and each word typed replaces it.
        let replacing = !refreshing && model.searchGuide?.isComplete == true
        if !refreshing, !replacing {
            model.setSearchGuide(scoped(LiveTVSearchGuide(pending: query, window: window, interval: interval)))
        }
        if replacing {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        guard !request.programs.channelIDs.isEmpty else {
            model.setSearchGuide(scoped(LiveTVSearchGuide(programs: [], query: query, window: window, interval: interval, now: model.now)))
            return
        }
        do {
            // Coalesce listing bursts only once there's a programme to show. An empty answer during
            // startup can be superseded as soon as the saved guide becomes available.
            if refreshing, model.searchGuide?.channelIDs.isEmpty == false {
                try await Task.sleep(for: .milliseconds(1_500))
            }
            let programs = try await imports.searchPrograms(
                query: query, range: interval, limit: LiveTVProgramSearchResults.maximumLimit,
                allowedChannelIDs: request.programs.channelIDs, catalog: model)
            try Task.checkCancellation()
            let available = programs.filter { imports.isProgramSearchResultAvailable($0, catalog: model) }
            model.setSearchGuide(scoped(LiveTVSearchGuide(
                programs: available, query: query, window: window, interval: interval, now: model.now)))
        } catch {
            guard !Task.isCancelled, !refreshing else { return }
            // The guide shows the channels whose name matches; the summary says nothing was found to air.
            model.setSearchGuide(scoped(LiveTVSearchGuide(programs: [], query: query, window: window, interval: interval, now: model.now)))
        }
    }
}

extension View {
    func searchGuideUpdates(
        model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel, query: String, window: LiveTVSearchWindow,
        includesNamedChannels: Bool = true
    ) -> some View {
        modifier(PrototypeSearchGuideUpdates(
            model: model, imports: imports, query: query, window: window, includesNamedChannels: includesNamedChannels))
    }
}
