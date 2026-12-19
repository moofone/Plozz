#if os(iOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// Set Up My Channels on iPhone and iPad (the tvOS lineup sheet): which countries, regions and groups without a country are loaded at
/// all, and what is always kept. "N of M channels" follows the draft; Find a country narrows the lists. Nothing changes until Apply;
/// each visit starts again from the saved lineup, so leaving without Apply drops the draft (the tvOS Back).
struct LiveTVMobileLineupForm: View {
    let lineup: LiveTVLineupState
    /// Saves the lineup (the guide also reloads its channels when it changed).
    let onApply: () -> Void
    /// Settings' Hidden Channels row (`liveTVHiddenChannelsRow`), shown with Always Keep.
    var hiddenChannelsRow: AnyView?

    @State private var query = ""
    /// The draft starts from the saved lineup once, when the page first appears (not again on returning from Hidden Channels).
    @State private var began = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette

    var body: some View {
        let sections = lineup.sections(query: query, locale: locale)
        let browsing = query.trimmingCharacters(in: .whitespaces).isEmpty
        Form {
            Section {
                EmptyView()
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LiveTVGlassLineupText.countResource(kept: lineup.draftCount, total: lineup.totalCount, locale: locale))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("live-tv-lineup-count")
                    Text(LiveTVGlassLineupText.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .textCase(nil)
                .padding(.bottom, 4)
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.chips) { chip in
                        Toggle(isOn: Binding(get: { chip.isOn }, set: { _ in lineup.toggle(chip) })) {
                            HStack(spacing: 8) {
                                Text(verbatim: chip.title)
                                if chip.kind == .adult {
                                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Text(verbatim: chip.count.formatted(.number.locale(locale)))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        // Adult is listed but stays off until a Parental PIN prompt guards it (as on tvOS).
                        .disabled(chip.kind == .adult && !lineup.isAdultAvailable)
                        .accessibilityIdentifier("live-tv-lineup-\(section.id)-\(chip.id)")
                    }
                } header: {
                    Text(verbatim: section.title)
                } footer: {
                    if section.kind == .withoutCountry { Text(LiveTVGlassLineupText.withoutCountryNote) }
                    if section.kind == .adult { Text(LiveTVGlassLineupText.adultNote) }
                }
            }
            if sections.isEmpty, !browsing {
                Text(LiveTVGlassLineupText.noMatchResource(query))
                    .foregroundStyle(.secondary)
            }
            if browsing {
                Section {
                    ForEach(LiveTVGlassLineupText.keepRows, id: \.keep) { row in
                        Toggle(isOn: Binding(get: { lineup.isOn(row.keep) }, set: { _ in lineup.toggleKeep(row.keep) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title)
                                if let note = row.note {
                                    Text(note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("live-tv-lineup-keep-\(row.keep.rawValue)")
                    }
                    if let hiddenChannelsRow { hiddenChannelsRow }
                } header: {
                    Text(LiveTVGlassLineupText.alwaysKeep)
                }
            }
        }
        // The app's native switch (system tint): the white dark-mode accent would hide the thumb of an "on" switch.
        .toggleStyle(SettingsSwitchToggleStyle())
        .scrollContentBackground(.hidden)
        .background { AppBackground(palette: palette) }
        .searchable(
            text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(LiveTVGlassLineupText.findCountry))
        .navigationTitle(Text(LiveTVGlassLineupText.title))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    onApply()
                    dismiss()
                } label: {
                    Text(LiveTVGlassLineupText.apply)
                }
                .disabled(!lineup.hasChanges)
                .accessibilityIdentifier("live-tv-lineup-apply")
            }
        }
        .onAppear {
            guard !began else { return }
            began = true
            lineup.beginEditing()
        }
        .accessibilityIdentifier("live-tv-lineup")
    }
}

/// Settings > Live TV > My Channels > Set Up My Channels on iPhone and iPad: the same page, editing the same saved lineup. Apply saves it;
/// an open guide reloads its channels from it (`LiveTVLineupStore.didSave`).
public struct LiveTVLineupSettingsLink: View {
    private let namespace: String?
    @State private var lineup: LiveTVLineupState
    @Environment(\.liveTVHiddenChannelsRow) private var hiddenChannelsRow

    public init(namespace: String?) {
        self.namespace = namespace
        _lineup = State(initialValue: LiveTVLineupState(store: LiveTVLineupStore(namespace: namespace)))
    }

    public var body: some View {
        SettingsSectionGroup("My Channels") {
            SettingsPageLink {
                LiveTVLineupSettingsEditor(namespace: namespace, hiddenChannelsRow: hiddenChannelsRow)
            } label: {
                SettingsDisclosureLabel {
                    VStack(alignment: .leading, spacing: 2) {
                        Label {
                            Text(LiveTVFilterOption.setUp.title)
                        } icon: {
                            Image(systemName: LiveTVFilterOption.setUp.icon)
                        }
                        LiveTVLineupSummary(lineup: lineup)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 36)
                    }
                }
            }
            .settingsActionRow()
            .accessibilityIdentifier("live-tv-settings-set-up-my-channels")
        } footer: {
            Text("Your pre-filtered channel list.")
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVLineupStore.didSave)) { _ in
            _ = lineup.reloadSaved()
        }
    }
}

/// The page behind the Settings link. It edits its own copy of the saved lineup, made when the page opens and dropped when it closes,
/// so leaving without Apply discards the draft (the tvOS Back) and the link's summary always shows the saved lineup.
private struct LiveTVLineupSettingsEditor: View {
    let namespace: String?
    let hiddenChannelsRow: AnyView?
    @State private var lineup: LiveTVLineupState?

    var body: some View {
        Group {
            if let lineup {
                LiveTVMobileLineupForm(lineup: lineup, onApply: { _ = lineup.apply() }, hiddenChannelsRow: hiddenChannelsRow)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if lineup == nil { lineup = LiveTVLineupState(store: LiveTVLineupStore(namespace: namespace)) }
        }
    }
}
#endif
