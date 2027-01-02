#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVLineupSummary: View {
    let lineup: LiveTVLineupState
    @Environment(\.locale) private var locale

    var body: some View {
        let countries = lineup.sections().first { $0.kind == .countries }?.chips.filter(\.isOn).map(\.title) ?? []
        let channels = LiveTVDisplayText.resolve("\(lineup.draftCount) channels", locale: locale)
        let lines = Self.candidates(countries: countries, channels: channels, locale: locale)
        ViewThatFits(in: .horizontal) {
            ForEach(lines.indices, id: \.self) { index in
                Text(verbatim: lines[index]).lineLimit(1)
            }
        }
    }

    static func candidates(countries: [String], channels: String, locale: Locale = .current) -> [String] {
        countries.indices.map { omitted in
            let names = countries.dropLast(omitted).formatted(.list(type: .and, width: .narrow).locale(locale))
            if omitted > 0 {
                return LiveTVDisplayText.resolve("\(names) +\(omitted) more · \(channels)", locale: locale)
            }
            return "\(names) · \(channels)"
        } + [channels]
    }
}

public struct LiveTVLineupSettingsLink: View {
    private let namespace: String?
    private let adultAccess: @MainActor () -> LiveTVAdultAccess?
    @State private var lineup: LiveTVLineupState
    @State private var isPresented = false
    @Environment(\.liveTVHiddenChannelsRow) private var hiddenChannelsRow

    public init(namespace: String?, adultAccess: @escaping @MainActor () -> LiveTVAdultAccess?) {
        self.namespace = namespace
        self.adultAccess = adultAccess
        let lineup = LiveTVLineupState(store: LiveTVLineupStore(namespace: namespace))
        lineup.adultAccess = adultAccess
        _lineup = State(initialValue: lineup)
    }

    public var body: some View {
        SettingsSectionGroup("My Channels") {
            Button { isPresented = true } label: {
                SettingsRowLabel(icon: "slider.horizontal.3", title: Text(LiveTVFilterOption.setUp.title), secondary: {
                    LiveTVLineupSummary(lineup: lineup)
                }, trailing: {
                    LiveTVSourceChevron()
                })
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            .accessibilityIdentifier("live-tv-settings-set-up-my-channels")
            .settingsSearchAnchor("live-tv-my-channels")
        }
        .sectionDescription(Text("Your pre-filtered channel list."))
        .settingsPageDestination(isPresented: $isPresented) {
            LiveTVLineupSettingsPage(namespace: namespace, adultAccess: adultAccess, hiddenChannelsRow: hiddenChannelsRow)
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVLineupStore.didSave)) { _ in
            _ = lineup.reloadSaved()
        }
    }
}

public struct LiveTVVODFilterSettingsLink: View {
    private let sources: [LiveTVServerChoice]
    private let canManage: @MainActor () -> Bool
    @Environment(LiveTVVODFilterModel.self) private var vodFilter: LiveTVVODFilterModel?

    public init(
        sources: [LiveTVServerChoice],
        canManage: @escaping @MainActor () -> Bool
    ) {
        self.sources = sources
        self.canManage = canManage
    }

    public var body: some View {
        if let vodFilter {
            let supported = sources.filter { vodFilter.isSupported(accountID: $0.id) }
            if !supported.isEmpty {
                SettingsSectionGroup("Movies & TV Shows") {
                    ForEach(supported) { source in
                        LiveTVVODFilterSettingsRow(
                            vodFilter: vodFilter,
                            source: source,
                            showsSourceName: supported.count > 1,
                            canManage: canManage
                        )
                    }
                }
                .sectionDescription(Text("Your pre-filtered movies and TV shows."))
            }
        }
    }
}

private struct LiveTVVODFilterSettingsRow: View {
    let vodFilter: LiveTVVODFilterModel
    let source: LiveTVServerChoice
    let showsSourceName: Bool
    let canManage: @MainActor () -> Bool
    @State private var isPresented = false
    @Environment(\.locale) private var locale

    var body: some View {
        Button { isPresented = true } label: {
            SettingsRowLabel(
                icon: "slider.horizontal.3",
                title: showsSourceName ? Text(verbatim: source.name) : Text("Set Up Movies & TV Shows"),
                secondary: {
                    Text(verbatim: vodFilter.summary(for: source.id, locale: locale))
                },
                trailing: {
                    LiveTVSourceChevron()
                }
            )
        }
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        .accessibilityIdentifier("live-tv-settings-set-up-vod-filter-\(source.id)")
        .settingsPageDestination(isPresented: $isPresented) {
            if canManage() {
                LiveTVVODFilterPage(
                    model: vodFilter,
                    accountID: source.id,
                    sourceName: source.name,
                    canManage: canManage
                )
            } else {
                ContentUnavailableView("Source unavailable", systemImage: "lock")
            }
        }
    }
}

struct LiveTVLineupSettingsPage: View {
    @State private var lineup: LiveTVLineupState
    private let hiddenChannelsRow: AnyView?

    init(namespace: String?, adultAccess: @escaping @MainActor () -> LiveTVAdultAccess?, hiddenChannelsRow: AnyView? = nil) {
        let lineup = LiveTVLineupState(store: LiveTVLineupStore(namespace: namespace))
        lineup.adultAccess = adultAccess
        _lineup = State(initialValue: lineup)
        self.hiddenChannelsRow = hiddenChannelsRow
    }

    @SettingsPageDismiss private var dismiss

    var body: some View {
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
