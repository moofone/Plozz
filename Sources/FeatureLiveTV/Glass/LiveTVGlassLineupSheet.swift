#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// Set Up My Channels: the tag sheet, with countries instead of tags. Title, live "N of M channels" and Apply (dim until something
/// changed), a subtitle and "Find a country", then Countries, Regions, Without a Country, Adult and Always Keep, each country a bare word
/// with its count. Nothing changes until Apply; Back discards. Like the tag sheet, it fills the screen and gives each section a row: its name in a column at the left, its chips
/// beside it. Laid out in 1080p units; the host draws it scaled.
struct LiveTVGlassLineupSheet: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics
    typealias Layout = LiveTVGlassLineupMetrics

    let state: LiveTVLineupState
    let size: CGSize
    /// Applies the draft; the host then reloads and goes back.
    let onApply: () -> Void
    let onBack: () -> Void
    /// From Settings: its Hidden Channels row, as a last section.
    var hiddenChannelsRow: AnyView? = nil

    @State private var query = ""
    @State private var isAskingForQuery = false
    @State private var alertText = ""
    @FocusState private var focus: Control?
    @Environment(\.locale) private var locale

    enum Control: Hashable { case apply, search }

    var body: some View {
        ZStack(alignment: .topLeading) {
            titleRow
                .offset(x: Metrics.padding, y: Metrics.padding)
            Text(LiveTVGlassLineupText.subtitle)
                .font(.system(size: Layout.subtitleSize))
                .foregroundStyle(LiveTVGlassInk.menuSecondary)
                .lineLimit(1)
                .frame(width: size.width - 2 * Metrics.padding, alignment: .leading)
                .offset(x: Metrics.padding, y: Layout.subtitleTop)
            searchField
                .frame(width: Metrics.searchWidth, height: Metrics.chipHeight)
                // Full width: a chip anywhere below can move Up into the row and reach the field.
                .frame(width: size.width - 2 * Metrics.padding, alignment: .leading)
                .focusSection()
                .offset(x: Metrics.padding, y: Layout.fixedRowTop)
            LiveTVGlassLineupChips(state: state, query: query, hiddenChannelsRow: hiddenChannelsRow)
                .frame(width: size.width, height: size.height - Layout.fixedHeight)
                .focusSection()
                .offset(y: Layout.fixedHeight)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .liveTVGlassSurface(cornerRadius: Metrics.cornerRadius)
        .focusSection()
        .onExitCommand { TVBackConsumption.closePanel("lineupSheet") { onBack() } }
        .alert(LiveTVGlassLineupText.findCountry, isPresented: $isAskingForQuery) {
            TextField(text: $alertText) { Text(LiveTVGlassLineupText.findCountry) }
            Button("Find") { query = alertText.trimmingCharacters(in: .whitespacesAndNewlines) }
            Button("Clear", role: .destructive) { query = "" }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// As the tag sheet's: the title and the live count on the left, Apply at the line's end (dim until something changed).
    private var titleRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 20) {
                Text(LiveTVGlassLineupText.title)
                    .font(.system(size: Metrics.titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(LiveTVGlassLineupText.countResource(kept: state.draftCount, total: state.totalCount, locale: locale))
                    .font(.system(size: Metrics.noteSize).monospacedDigit())
                    .foregroundStyle(LiveTVGlassInk.menuSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity)
            .padding(.trailing, 24)
            Button { if state.hasChanges { onApply() } } label: {
                LiveTVGlassSheetButtonLabel(
                    title: Text(LiveTVGlassLineupText.apply), isPrimary: state.hasChanges, isDisabled: !state.hasChanges)
            }
            .buttonStyle(LiveTVGlassButtonStyle())
            .focusEffectDisabled()
            .focused($focus, equals: .apply)
        }
        .frame(width: size.width - 2 * Metrics.padding, height: Metrics.chipHeight, alignment: .leading)
        .offset(y: -2)
        .focusSection()
    }

    /// "Find a country": Select opens the tvOS keyboard in a text-input alert, as the tag sheet's search does. Up goes to Apply.
    private var searchField: some View {
        Button {
            alertText = query
            isAskingForQuery = true
        } label: {
            LiveTVGlassSheetFieldLabel(
                text: query, isPlaceholder: query.isEmpty, placeholder: LiveTVGlassLineupText.findCountry, symbol: .search)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .search)
        .onMoveCommand { if $0 == .up { focus = .apply } }
        .accessibilityLabel(Text(LiveTVGlassLineupText.findCountry))
        .accessibilityValue(query)
    }
}

private struct LiveTVGlassLineupChips: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics
    typealias Layout = LiveTVGlassLineupMetrics
    typealias Columns = LiveTVGlassTagSheetMetrics

    let state: LiveTVLineupState
    let query: String
    let hiddenChannelsRow: AnyView?
    @FocusState private var focusedKey: String?
    @Environment(\.locale) private var locale

    var body: some View {
        let sections = state.sections(query: query, locale: locale)
        let browsing = query.trimmingCharacters(in: .whitespaces).isEmpty
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    row(Text(verbatim: section.title), first: index == 0, height: Metrics.chipHeight) {
                        LiveTVGlassFlowLayout(spacing: Layout.wordGap, lineSpacing: Layout.lineGap) {
                            ForEach(section.chips) { chip in
                                Button { state.toggle(chip) } label: {
                                    LiveTVGlassTagWordLabel(
                                        title: chip.title, query: query, isPicked: chip.isOn,
                                        count: chip.count.formatted(),
                                        trailingSymbol: chip.kind == .adult ? "lock.fill" : nil)
                                }
                                .buttonStyle(LiveTVGlassButtonStyle())
                                .focusEffectDisabled()
                                .focused($focusedKey, equals: "\(section.id):\(chip.id)")
                                .accessibilityAddTraits(chip.isOn ? .isSelected : [])
                            }
                        }
                        // The words' own padding sits outside the column: the first word's text is on the column's edge.
                        .padding(.horizontal, -Columns.tagPadding)
                        if section.kind == .withoutCountry { note(LiveTVGlassLineupText.withoutCountryNote) }
                        if section.kind == .adult { note(LiveTVGlassLineupText.adultNote) }
                    }
                }
                if sections.isEmpty {
                    Text(LiveTVGlassLineupText.noMatchResource(query))
                        .font(.system(size: Columns.labelSize, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(height: Metrics.chipHeight, alignment: .leading)
                }
                if browsing {
                    row(Text(LiveTVGlassLineupText.alwaysKeep), first: sections.isEmpty,
                        height: LiveTVGlassLineupText.keepRows.first?.height ?? Metrics.chipHeight) {
                        ForEach(LiveTVGlassLineupText.keepRows, id: \.keep) { keep in
                            Button { state.toggleKeep(keep.keep) } label: { KeepRowLabel(row: keep, isOn: state.isOn(keep.keep)) }
                                .buttonStyle(LiveTVGlassButtonStyle())
                                .focusEffectDisabled()
                                .focused($focusedKey, equals: "keep:\(keep.keep.rawValue)")
                        }
                    }
                    if let hiddenChannelsRow {
                        row(Text("Hidden"), first: false, height: Metrics.chipHeight) {
                            hiddenChannelsRow
                            note("Channels you hid one by one.")
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.padding)
            .padding(.top, 10)
            .padding(.bottom, Metrics.bottomFade)
        }
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Metrics.bottomFade)
            }
        }
        .onAppear {
            if focusedKey == nil, let section = sections.first, let chip = section.chips.first { focusedKey = "\(section.id):\(chip.id)" }
        }
    }

    /// One section: its name in the left column, level with its first row; its content beside it; a hairline above all but the first.
    private func row<Content: View>(
        _ title: Text, first: Bool, height: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            title
                .font(.system(size: Columns.labelSize, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(2)
                .frame(width: Columns.labelColumn, height: height, alignment: .leading)
            VStack(alignment: .leading, spacing: Metrics.spacing) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, first ? 0 : Columns.sectionGap)
        .padding(.bottom, Metrics.spacing)
        .overlay(alignment: .top) {
            if !first {
                Rectangle().fill(.white.opacity(0.1)).frame(height: 1).offset(y: Columns.sectionGap / 2)
            }
        }
    }

    private func note(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(.system(size: Layout.sublabelSize))
            .foregroundStyle(LiveTVGlassInk.menuSecondary)
    }
}

private struct KeepRowLabel: View {
    typealias Metrics = LiveTVGlassTagPickerMetrics
    typealias Layout = LiveTVGlassLineupMetrics

    let row: LiveTVGlassLineupText.KeepRow
    let isOn: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.system(size: Metrics.fontSize, weight: .semibold)).foregroundStyle(.white)
                if let note = row.note {
                    Text(note).font(.system(size: 22)).foregroundStyle(.white.opacity(0.5))
                }
            }
            Spacer(minLength: 0)
            Text(isOn ? "On" : "Off")
                .font(.system(size: Metrics.fontSize, weight: .medium))
                .foregroundStyle(.white.opacity(isOn ? 0.9 : 0.5))
        }
        .padding(.horizontal, Metrics.chipPadding)
        .frame(height: row.height)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: Layout.keepRowRadius).fill(.white.opacity(isFocused ? 0.26 : 0.1)))
        .scaleEffect(isFocused ? 1.03 : 1)
        .shadow(color: .black.opacity(isFocused ? 0.7 : 0), radius: 14, x: 0, y: 14)
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
#endif
