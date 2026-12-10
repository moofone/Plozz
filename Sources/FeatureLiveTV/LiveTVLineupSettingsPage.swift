#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// Settings > Live TV > Set Up My Channels: the guide's My Channels sheet (countries, regions, groups without a country and Always
/// Keep) as a settings page. It edits the same saved lineup; Apply saves it, and an open guide reloads its channels from it
/// (`LiveTVLineupStore.didSave`). Nothing changes until Apply; leaving the page discards the draft.
public struct LiveTVLineupSettingsLink: View {
    private let namespace: String?
    @State private var lineup: LiveTVLineupState
    @State private var isPresented = false
    @Environment(\.liveTVHiddenChannelsRow) private var hiddenChannelsRow

    public init(namespace: String?) {
        self.namespace = namespace
        _lineup = State(initialValue: LiveTVLineupState(store: LiveTVLineupStore(namespace: namespace)))
    }

    public var body: some View {
        SettingsSectionGroup("My Channels") {
            Button { isPresented = true } label: {
                SettingsRowLabel(icon: "slider.horizontal.3", title: Text(verbatim: LiveTVFilterOption.setUp.title), secondary: {
                    LiveTVLineupSummary(lineup: lineup)
                }, trailing: {
                    LiveTVSourceChevron()
                })
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            .accessibilityIdentifier("live-tv-settings-set-up-my-channels")
        }
        .sectionDescription(Text("Your pre-filtered channel list."))
        .settingsPageDestination(isPresented: $isPresented) {
            LiveTVLineupSettingsPage(namespace: namespace, hiddenChannelsRow: hiddenChannelsRow)
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVLineupStore.didSave)) { _ in
            _ = lineup.reloadSaved()
        }
    }
}

/// "Canada, United States, France +2 more · 13,204 channels": the countries that are on, as many as fit on one line.
struct LiveTVLineupSummary: View {
    let lineup: LiveTVLineupState

    var body: some View {
        let countries = lineup.sections().first { $0.kind == .countries }?.chips.filter(\.isOn).map(\.title) ?? []
        let channels = String(localized: "\(lineup.draftCount) channels")
        ViewThatFits(in: .horizontal) {
            ForEach(Self.candidates(countries: countries, channels: channels), id: \.self) { line in
                Text(verbatim: line).lineLimit(1)
            }
        }
    }

    /// Every country first, then one fewer each time with "+N more", down to the channel count alone.
    static func candidates(countries: [String], channels: String) -> [String] {
        guard !countries.isEmpty else { return [channels] }
        return (1...countries.count).reversed().map { shown in
            let rest = countries.count - shown
            let names = countries.prefix(shown).formatted(.list(type: .and, width: .narrow))
            let more = rest > 0 ? " " + String(localized: "+\(rest) more") : ""
            return "\(names)\(more) · \(channels)"
        } + [channels]
    }
}

struct LiveTVLineupSettingsPage: View {
    @State private var lineup: LiveTVLineupState
    /// From Settings: its Hidden Channels row (see `liveTVHiddenChannelsRow`).
    private let hiddenChannelsRow: AnyView?

    init(namespace: String?, hiddenChannelsRow: AnyView? = nil) {
        _lineup = State(initialValue: LiveTVLineupState(store: LiveTVLineupStore(namespace: namespace)))
        self.hiddenChannelsRow = hiddenChannelsRow
    }

    @SettingsPageDismiss private var dismiss

    var body: some View {
        // The guide's sheet, over the whole page: each section's name in a column at the left, its chips beside it.
        GeometryReader { proxy in
            let margin = LiveTVGlassTagSheetMetrics.margin
            LiveTVGlassLineupSheet(
                state: lineup,
                size: CGSize(width: proxy.size.width - 2 * margin, height: proxy.size.height - 2 * margin),
                onApply: {
                    _ = lineup.apply()
                    dismiss()
                },
                onBack: { dismiss() },
                hiddenChannelsRow: hiddenChannelsRow
            )
            .offset(x: margin, y: margin)
        }
        .ignoresSafeArea()
        .onAppear { lineup.beginEditing() }
    }
}

#endif
