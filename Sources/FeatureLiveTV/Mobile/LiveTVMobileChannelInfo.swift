#if os(iOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

/// What the channel info sheet can do. The host (`LiveTVPrototypeView`) closes the sheet before it plays or opens another sheet.
struct LiveTVMobileChannelInfoActions {
    var watch: () -> Void
    /// Nil while Multiview channels are being chosen.
    var multiview: (() -> Void)?
    var toggleFavorite: () -> Void
    var changeLogo: () -> Void
    /// Remind Me on the programme the sheet headlines (a later one).
    var remind: () -> Void
    /// Remind Me on one of the Upcoming programmes, by identifier.
    var remindUpcoming: (String) -> Void
    var isUpcomingReminded: (String) -> Bool
}

/// The channel info sheet on iPhone and iPad (the tvOS right channel panel, I1–I4): the logo (or, for a two-team event, the matchup
/// card), number and name, its providers and quality; what is on now (or next) with time left and the description; Watch / Resume /
/// Watch Live, Remind Me, favourite, Multiview and Change Logo; then Upcoming, with a Tomorrow separator. The content comes from the same
/// `LiveTVGlassChannelPanelContent` the tvOS panel draws, read in this body so it follows the model.
struct LiveTVMobileChannelInfoSheet: View {
    let content: () -> LiveTVGlassChannelPanelContent?
    let actions: LiveTVMobileChannelInfoActions
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            Group {
                if let content = content() {
                    sheet(content)
                } else {
                    ContentUnavailableView("Channel unavailable", systemImage: "tv.slash")
                }
            }
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("live-tv-close-sheet")
                }
            }
            .background { AppBackground(palette: palette) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("live-tv-channel-info")
    }

    private func sheet(_ content: LiveTVGlassChannelPanelContent) -> some View {
        List {
            Section {
                header(content)
                    .listRowBackground(Color.clear)
                    // Row-content insets (not zero): the header lines up with the text in the cards below, and the number's
                    // leading digit is not clipped at the row's edge.
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            Section {
                nowBlock(content)
                actionRow(content)
            }
            if !content.upcoming.isEmpty {
                Section {
                    ForEach(rows(content.upcoming)) { row in
                        switch row {
                        case .separator:
                            Text("Tomorrow")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                        case let .program(program):
                            upcomingRow(program)
                        }
                    }
                } header: {
                    Text("Upcoming")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .navigationTitle(Text(verbatim: content.channelName))
    }

    /// The Tomorrow separator goes before the first programme that starts tomorrow.
    private func rows(_ programs: [LiveTVGlassUpcomingProgram]) -> [LiveTVGlassUpcomingRow] {
        var rows: [LiveTVGlassUpcomingRow] = []
        var separated = false
        for program in programs {
            if program.startsTomorrow, !separated {
                rows.append(.separator)
                separated = true
            }
            rows.append(.program(program))
        }
        return rows
    }

    @ViewBuilder
    private func header(_ content: LiveTVGlassChannelPanelContent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let matchup = content.matchup {
                LiveTVMobileMatchupCard(matchup: matchup)
            } else if !content.isEvent {
                ZStack(alignment: .topTrailing) {
                    ChannelLogoArtwork(
                        name: content.channelName, logoURL: content.logoURL, size: CGSize(width: 180, height: 72),
                        cornerRadius: 12, artworkInset: 8, logoNeedsDarkBackground: content.logoNeedsDarkBackground,
                        placeholderScreeningKey: content.placeholderScreeningKey)
                    if let badge = content.qualityBadge {
                        Text(verbatim: badge)
                            .font(.caption2.weight(.heavy))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.ultraThinMaterial, in: Capsule())
                            .offset(x: 6, y: -6)
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !content.numberText.isEmpty {
                    Text(verbatim: content.numberText)
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: content.channelName)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
            }
            if !content.sourceNames.isEmpty {
                HStack(spacing: 6) {
                    ForEach(content.sourceNames, id: \.self) { name in
                        Text(verbatim: name)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func nowBlock(_ content: LiveTVGlassChannelPanelContent) -> some View {
        if let now = content.now {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: now.title)
                    .font(.headline)
                    .lineLimit(3)
                if !now.meta.isEmpty {
                    Text(verbatim: now.meta)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let progress = now.progress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .tint(.accentColor)
                }
                if let description = now.description, !description.isEmpty {
                    Text(verbatim: description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        } else {
            Text("No guide information")
                .foregroundStyle(.secondary)
        }
    }

    /// Remind Me leads for a programme that starts later (I1); Watch otherwise. Then favourite, Multiview and Change Logo.
    private func actionRow(_ content: LiveTVGlassChannelPanelContent) -> some View {
        HStack(spacing: 10) {
            if let reminder = content.reminder {
                Button(action: actions.remind) {
                    Label(reminder.isSet ? LocalizedStringKey("Reminder Set") : "Remind Me", systemImage: reminder.isSet ? "bell.fill" : "bell")
                        .frame(maxWidth: .infinity)
                        // The accent is monochrome (white on dark themes): the label takes its inverse so it stays readable.
                        .foregroundStyle(palette.onAccent)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("live-tv-panel-remind")
            }
            if content.canWatch {
                Button(action: actions.watch) {
                    Label {
                        Text(content.watchTitle)
                    } icon: {
                        Image(systemName: "play.fill")
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(content.reminder == nil ? palette.onAccent : palette.primaryText)
                }
                .buttonStyle(content.reminder == nil ? AnyPrimitiveButtonStyle(.borderedProminent) : AnyPrimitiveButtonStyle(.bordered))
                .accessibilityIdentifier("live-tv-panel-watch")
            }
            Button(action: actions.toggleFavorite) {
                Image(systemName: content.isFavorite ? "star.fill" : "star")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(Text(content.isFavorite ? LocalizedStringKey("Remove from Favorites") : "Add to Favorites"))
            .accessibilityIdentifier("live-tv-panel-favourite")
            if let multiview = actions.multiview {
                Button(action: multiview) {
                    Image(systemName: "square.grid.2x2")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(Text("Add to Multiview"))
                .accessibilityIdentifier("live-tv-panel-multiview")
            }
            if content.canChangeLogo {
                Button(action: actions.changeLogo) {
                    Image(systemName: "photo")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(Text("Change Logo"))
                .accessibilityIdentifier("live-tv-info-change-logo")
            }
        }
        .controlSize(.large)
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
    }

    private func upcomingRow(_ program: LiveTVGlassUpcomingProgram) -> some View {
        let isReminded = actions.isUpcomingReminded(program.id)
        return HStack(spacing: 12) {
            Text(verbatim: program.timeText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 52, alignment: .leading)
            Text(verbatim: program.title)
                .lineLimit(1)
            Spacer(minLength: 8)
            if isReminded {
                Image(systemName: "bell.fill")
                    .font(.caption)
                    .foregroundStyle(.tint)
                    .accessibilityLabel(Text("Reminder Set"))
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button(isReminded ? LocalizedStringKey("Remove Reminder") : "Remind Me", systemImage: isReminded ? "bell.slash" : "bell") {
                actions.remindUpcoming(program.id)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(isReminded ? LocalizedStringKey("Remove Reminder") : "Remind Me", systemImage: isReminded ? "bell.slash" : "bell") {
                actions.remindUpcoming(program.id)
            }
            .tint(.orange)
        }
        .accessibilityIdentifier("live-tv-panel-upcoming-\(program.id)")
    }
}

/// A primitive button style chosen at run time (bordered or bordered-prominent).
private struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView

    init<Style: PrimitiveButtonStyle>(_ style: Style) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

/// The two-team event card (the tvOS matchup card): each team's crest and name, AWAY and HOME for `A @ B`, and between them LIVE or the
/// start time over the league badge (or the sport's glyph).
struct LiveTVMobileMatchupCard: View {
    let matchup: LiveTVGlassMatchup

    var body: some View {
        HStack(spacing: 8) {
            side(name: matchup.leftTeam, crest: matchup.crests.first ?? nil, label: matchup.hasAwayHome ? "AWAY" : nil)
            centre
            side(name: matchup.rightTeam, crest: matchup.crests.dropFirst().first ?? nil, label: matchup.hasAwayHome ? "HOME" : nil)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(
            "\(matchup.leftTeam) versus \(matchup.rightTeam)",
            comment: "Accessibility label of the sports matchup card. The first and second %@ are team names."))
        .accessibilityIdentifier("live-tv-matchup")
    }

    private func side(name: String, crest: URL?, label: LocalizedStringResource?) -> some View {
        VStack(spacing: 6) {
            Group {
                if let crest {
                    ChannelLogoArtwork(name: "", logoURL: crest, size: CGSize(width: 56, height: 56), cornerRadius: 0, artworkInset: 0,
                                       style: .bare())
                } else {
                    Image(systemName: matchup.glyphSymbol)
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 56, height: 56)
            Text(verbatim: name)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if let label {
                Text(label)
                    .font(.caption2.weight(.bold))
                    .tracking(1)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var centre: some View {
        VStack(spacing: 6) {
            if let badge = matchup.leagueBadgeURL {
                ChannelLogoArtwork(name: "", logoURL: badge, size: CGSize(width: 40, height: 28), cornerRadius: 0, artworkInset: 0,
                                   style: .bare())
            } else {
                Image(systemName: matchup.glyphSymbol).foregroundStyle(.secondary)
            }
            if matchup.isLive {
                Text(LocalizedStringResource(
                    "liveTV.matchup.liveBadge", defaultValue: "LIVE", comment: "Badge on the sports matchup card while the event is on."))
                    .font(.caption.weight(.heavy))
                    .tracking(1.5)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.red, in: Capsule())
                    .foregroundStyle(.white)
            } else if let start = matchup.startText {
                Text(verbatim: start)
                    .font(.caption.weight(.semibold).monospacedDigit())
            } else {
                Text("VS", comment: "Between the two team names on the sports matchup card.")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 64)
    }
}

/// "Turn On Reminders" on iPhone and iPad (the tvOS setup sheet, S1–S5): the first Remind Me of the session asks when the reminder comes
/// and what it does, then Turn On sets this programme's reminder; Not Now leaves reminders off. Session state only: nothing is scheduled.
struct LiveTVMobileReminderSetupSheet: View {
    let reminders: LiveTVReminderSession
    let program: LiveTVPrototypeProgram
    let onTurnOn: () -> Void
    let onNotNow: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "bell.badge")
                            .font(.system(size: 40))
                            .foregroundStyle(.tint)
                        Text("Get a banner before a programme starts.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                        Text(verbatim: program.title)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    Picker(selection: Binding(get: { reminders.lead }, set: { reminders.setLead($0) })) {
                        ForEach(LiveTVReminders.Lead.allCases, id: \.self) { lead in
                            Text(LiveTVReminderText.leadResource(lead)).tag(lead)
                        }
                    } label: {
                        Text("When")
                    }
                    .accessibilityIdentifier(LiveTVReminderSetupControl.when.accessibilityIdentifier)
                    Picker(selection: Binding(get: { reminders.action }, set: { reminders.setAction($0) })) {
                        ForEach(LiveTVReminders.Action.allCases, id: \.self) { action in
                            Text(LiveTVReminderText.actionResource(action)).tag(action)
                        }
                    } label: {
                        Text("Then")
                    }
                    .accessibilityIdentifier(LiveTVReminderSetupControl.then.accessibilityIdentifier)
                }
            }
            .scrollContentBackground(.hidden)
            .background { AppBackground(palette: palette) }
            .navigationTitle(Text("Turn On Reminders"))
            .toolbarTitleDisplayMode(.inline)
            // In the toolbar so both stay in reach at the medium height.
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onNotNow) { Text("Not Now") }
                        .accessibilityIdentifier(LiveTVReminderSetupControl.notNow.accessibilityIdentifier)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: onTurnOn) { Text("Turn On").fontWeight(.semibold) }
                        .accessibilityIdentifier(LiveTVReminderSetupControl.turnOn.accessibilityIdentifier)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(false)
        // Opened from Program details in search, the search bar takes the keyboard back as that sheet closes; it would cover the
        // pickers here, and this sheet has nothing to type.
        .onAppear {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .accessibilityIdentifier("live-tv-reminder-setup")
    }
}
#endif
