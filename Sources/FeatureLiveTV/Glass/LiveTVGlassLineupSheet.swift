#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

/// Set Up My Channels, Plozz-like: the whole screen less a 40 margin as one glass page. The title line carries "N of M channels" and
/// Apply (dim until something changed), a subtitle and "Find a country" follow, then the sections as rows of a label column and a content
/// column with hairlines between: Providers (Plays First, with two or more), Logos and Guide (each opens its own page), Countries,
/// Regions, Without a Country, Adult and Always Keep. Nothing changes until Apply; Back discards. Laid out in 1080p units; the host
/// draws it scaled.
struct LiveTVGlassLineupSheet: View {
    typealias Layout = LiveTVGlassLineupMetrics

    enum Page: Equatable {
        case main
        case sources(LiveTVSourcePriorityKind)
    }

    let state: LiveTVLineupState
    let size: CGSize
    /// Applies the draft; the host then reloads and goes back.
    let onApply: () -> Void
    let onBack: () -> Void

    @State private var page: Page
    @State private var query = ""
    /// The source picked up on a sources page, with the order it had, so Back can put it back.
    @State private var moving: (id: String, was: [LiveTVSourcePriority.Entry])?
    @State private var focusOnReturn: String?

    init(state: LiveTVLineupState, size: CGSize, initialPage: Page = .main, onApply: @escaping () -> Void, onBack: @escaping () -> Void) {
        self.state = state
        self.size = size
        self.onApply = onApply
        self.onBack = onBack
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            header
            switch page {
            case .main:
                LiveTVGlassLineupSearchField(query: $query)
                    .frame(width: Layout.fieldWidth, height: Layout.chipHeight)
                    .offset(x: Layout.padding, y: Layout.fixedRowTop)
                LiveTVGlassLineupBody(
                    state: state, query: query, focusOnReturn: $focusOnReturn,
                    open: { kind in
                        focusOnReturn = "nav:\(kind.rawValue)"
                        page = .sources(kind)
                    })
                    .frame(width: size.width, height: size.height - Layout.fixedHeight)
                    .focusSection()
                    .offset(y: Layout.fixedHeight)
            case .sources(let kind):
                LiveTVGlassLineupSourcesPage(state: state, kind: kind, moving: $moving)
                    .frame(width: size.width, height: size.height - Layout.sourcePageTop)
                    .focusSection()
                    .offset(y: Layout.sourcePageTop)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .liveTVGlassSurface(cornerRadius: Layout.cornerRadius)
        .focusSection()
        .onExitCommand { back() }
    }

    /// Back: a picked-up source goes back where it was; a sources page returns to My Channels; My Channels discards and leaves.
    private func back() {
        if case .sources(let kind) = page {
            if let moving {
                state.restoreSources(kind, to: moving.was)
                self.moving = nil
            } else {
                page = .main
            }
            return
        }
        TVBackConsumption.closePanel("lineupSheet") { onBack() }
    }

    private var header: some View {
        let kind: LiveTVSourcePriorityKind? = if case .sources(let kind) = page { kind } else { nil }
        let applyWidth = LiveTVGlassLineupApplyLabel.width
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 20) {
                Text(kind.map(LiveTVGlassLineupText.pageTitle) ?? LiveTVGlassLineupText.title)
                    .font(.system(size: Layout.titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if kind == nil {
                    Text(LiveTVGlassLineupText.count(kept: state.draftCount, total: state.totalCount))
                        .font(.system(size: Layout.countSize).monospacedDigit())
                        .foregroundStyle(LiveTVGlassLineupInk.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(width: size.width - 2 * Layout.padding - applyWidth - 24, height: Layout.titleHeight)
            .offset(x: Layout.padding, y: Layout.padding)
            Text(kind.map(LiveTVGlassLineupText.pageSubtitle) ?? LiveTVGlassLineupText.subtitle)
                .font(.system(size: Layout.subtitleSize, weight: .medium))
                .foregroundStyle(LiveTVGlassLineupInk.secondary)
                .lineLimit(1)
                .frame(width: size.width - 2 * Layout.padding, alignment: .leading)
                .offset(x: Layout.padding, y: Layout.padding + Layout.titleHeight + 10)
            // Changes wait for Apply on the main page; the sources pages have none (Back returns to it).
            if kind == nil {
                Button { if state.hasChanges { onApply() } } label: {
                    LiveTVGlassLineupApplyLabel(isEnabled: state.hasChanges)
                }
                .buttonStyle(LiveTVGlassButtonStyle())
                .focusEffectDisabled()
                .offset(x: size.width - Layout.padding - applyWidth, y: Layout.padding - 2)
            }
        }
    }
}

enum LiveTVGlassLineupInk {
    static let secondary = Color.white.opacity(0.6)
    static let hairline = Color.white.opacity(0.1)
    static let rowFill = Color.white.opacity(0.11)
    static let offFill = Color.white.opacity(0.06)
    static let offInk = Color.white.opacity(0.36)
    static let restingInk = Color.white.opacity(0.82)
}

// MARK: Marks

/// A focused mark is the white card with dark ink; nothing lifts.
private struct LiveTVGlassLineupFocusCard: ViewModifier {
    let isFocused: Bool
    let cornerRadius: CGFloat
    func body(content: Content) -> some View {
        content
            .background {
                if isFocused {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(LiveTVGlassInk.focusedFill)
                        .shadow(color: .black.opacity(0.6), radius: 15, x: 0, y: 14)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

extension View {
    fileprivate func lineupFocusCard(_ isFocused: Bool, cornerRadius: CGFloat) -> some View {
        modifier(LiveTVGlassLineupFocusCard(isFocused: isFocused, cornerRadius: cornerRadius))
    }
}

struct LiveTVGlassLineupApplyLabel: View {
    typealias Layout = LiveTVGlassLineupMetrics
    let isEnabled: Bool
    @Environment(\.isFocused) private var isFocused

    /// The label's width: the text at the chip's font plus the chip padding, as the mockup measures it.
    static var width: CGFloat {
        let font = UIFont.systemFont(ofSize: Layout.fontSize, weight: .semibold)
        return ceil((LiveTVGlassLineupText.apply as NSString).size(withAttributes: [.font: font]).width) + 2 * 26
    }

    var body: some View {
        Text(LiveTVGlassLineupText.apply)
            .font(.system(size: Layout.fontSize, weight: .semibold))
            .foregroundStyle(isFocused || isEnabled ? LiveTVGlassInk.focusedInk : LiveTVGlassLineupInk.offInk)
            .frame(width: Self.width, height: Layout.chipHeight)
            .background {
                if isFocused {
                    RoundedRectangle(cornerRadius: Layout.fontSize * Layout.focusRadiusFactor, style: .continuous)
                        .fill(LiveTVGlassInk.focusedFill)
                } else {
                    Capsule().fill(isEnabled ? Color.white : LiveTVGlassLineupInk.offFill)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

private struct LiveTVGlassLineupSearchField: View {
    typealias Layout = LiveTVGlassLineupMetrics
    @Binding var query: String
    @State private var isAskingForText = false
    @State private var alertText = ""

    var body: some View {
        Button {
            alertText = query
            isAskingForText = true
        } label: {
            LiveTVGlassLineupFieldLabel(query: query)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .alert(LiveTVGlassLineupText.findCountry, isPresented: $isAskingForText) {
            TextField(LiveTVGlassLineupText.findCountry, text: $alertText)
            Button(String(localized: "Find")) { query = alertText }
            Button(String(localized: "Clear"), role: .destructive) { query = "" }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .accessibilityLabel(LiveTVGlassLineupText.findCountry)
        .accessibilityValue(query)
    }
}

private struct LiveTVGlassLineupFieldLabel: View {
    typealias Layout = LiveTVGlassLineupMetrics
    let query: String
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: Layout.fontSize * 0.85, weight: .semibold))
            Text(query.isEmpty ? LiveTVGlassLineupText.findCountry : query)
                .foregroundStyle(query.isEmpty && !isFocused ? Color.white.opacity(0.46) : (isFocused ? LiveTVGlassInk.focusedInk : .white))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: Layout.fontSize, weight: .semibold))
        .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : LiveTVGlassLineupInk.restingInk)
        .padding(.horizontal, Layout.fontSize * 0.9)
        .frame(width: Layout.fieldWidth, height: Layout.chipHeight)
        .background {
            if isFocused {
                RoundedRectangle(cornerRadius: Layout.fontSize * Layout.focusRadiusFactor, style: .continuous).fill(LiveTVGlassInk.focusedFill)
            } else {
                Capsule().fill(LiveTVGlassLineupInk.rowFill)
            }
        }
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

/// A full-width row on an 11% fill: a title with an optional line under it, a value or chevron at the end.
struct LiveTVGlassLineupRowLabel: View {
    typealias Layout = LiveTVGlassLineupMetrics
    let title: String
    var subtitle: String?
    var value: String?
    var showsChevron = false
    var isDimmed = false
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: Layout.fontSize, weight: .semibold))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: Layout.sublabelSize, weight: .medium))
                        .foregroundStyle(isFocused ? Color.black.opacity(0.5) : Color.white.opacity(0.55))
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let value {
                Text(value).font(.system(size: Layout.fontSize, weight: .medium))
                    .foregroundStyle(isFocused ? Color.black.opacity(0.5) : Color.white.opacity(0.55))
                    .lineLimit(1)
            }
            if showsChevron {
                Image(systemName: "chevron.right").font(.system(size: Layout.fontSize * 0.8, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.black.opacity(0.5) : Color.white.opacity(0.55))
            }
        }
        .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : (isDimmed ? LiveTVGlassLineupInk.offInk : .white))
        .padding(.horizontal, Layout.fontSize * 1.1)
        .frame(maxWidth: .infinity)
        .frame(height: subtitle == nil ? Layout.rowHeightPlain : Layout.rowHeight)
        .background {
            if isFocused {
                RoundedRectangle(cornerRadius: Layout.rowRadius, style: .continuous).fill(LiveTVGlassInk.focusedFill)
                    .shadow(color: .black.opacity(0.6), radius: 15, x: 0, y: 14)
            } else {
                RoundedRectangle(cornerRadius: Layout.rowRadius, style: .continuous)
                    .fill(isDimmed ? LiveTVGlassLineupInk.offFill : LiveTVGlassLineupInk.rowFill)
            }
        }
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

/// A place, group or Adult as a bare tag: its name and count; a picked one has the accent checkmark and a white semibold name.
struct LiveTVGlassLineupTagLabel: View {
    typealias Layout = LiveTVGlassLineupMetrics
    let title: String
    let count: String
    var leadingSymbol: String?
    let isOn: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 12) {
            if isOn {
                Image(systemName: "checkmark").font(.system(size: Layout.fontSize * 0.75, weight: .bold))
                    .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : LiveTVGlassInk.selectedCheck)
            }
            if let leadingSymbol { Image(systemName: leadingSymbol).font(.system(size: Layout.fontSize * 0.85)) }
            Text(title).font(.system(size: Layout.fontSize, weight: .semibold))
            Text(count).font(.system(size: Layout.fontSize, weight: .medium).monospacedDigit())
                .foregroundStyle(isFocused ? Color.black.opacity(0.5) : Color.white.opacity(isOn ? 0.55 : 0.6))
        }
        .lineLimit(1)
        .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : (isOn ? Color.white : LiveTVGlassLineupInk.restingInk))
        .padding(.horizontal, Layout.chipInset)
        .frame(height: Layout.chipHeight)
        .lineupFocusCard(isFocused, cornerRadius: Layout.fontSize * Layout.focusRadiusFactor)
    }
}

/// Chips left to right, wrapping when the next does not fit, with the mockup's gaps (22 across, 2 down).
struct LiveTVGlassLineupTagFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        return place(subviews, width: width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = place(subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, result.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + LiveTVGlassLineupMetrics.chipGapY
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + LiveTVGlassLineupMetrics.chipGapX
            maxX = max(maxX, x - LiveTVGlassLineupMetrics.chipGapX)
            lineHeight = max(lineHeight, size.height)
        }
        return (frames, CGSize(width: min(width, maxX), height: y + lineHeight))
    }
}

// MARK: My Channels body

private struct LiveTVGlassLineupBody: View {
    typealias Layout = LiveTVGlassLineupMetrics

    let state: LiveTVLineupState
    let query: String
    @Binding var focusOnReturn: String?
    let open: (LiveTVSourcePriorityKind) -> Void
    @FocusState private var focusedKey: String?

    var body: some View {
        let visible = LiveTVGlassLineupSection.visible(state: state, query: query, isKidsProfile: state.isKidsProfile)
        let places = Dictionary(uniqueKeysWithValues: state.sections(query: query).map { ($0.kind, $0) })
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element) { index, section in
                    sectionRow(section, isFirst: index == 0, places: places)
                }
                if !visible.contains(where: { [.countries, .regions, .withoutCountry, .adult].contains($0) }),
                   !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(LiveTVGlassLineupText.noMatch(query))
                        .font(.system(size: Layout.noteSize, weight: .semibold))
                        .foregroundStyle(LiveTVGlassLineupInk.secondary)
                        .padding(.leading, Layout.padding + 4)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, Layout.bottomFade + 12)
        }
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Layout.bottomFade)
            }
        }
        .onAppear {
            if let key = focusOnReturn {
                focusedKey = key
                focusOnReturn = nil
            } else if focusedKey == nil {
                focusedKey = visible.first.map { firstKey(of: $0, places: places) } ?? nil
            }
        }
    }

    private func firstKey(of section: LiveTVGlassLineupSection, places: [LiveTVLineupSection.Kind: LiveTVLineupSection]) -> String? {
        switch section {
        case .providers: "plays"
        case .logosAndGuide: "nav:logo"
        case .alwaysKeep: "keep:\(LiveTVLineupKeep.favouritesAndRecents.rawValue)"
        case .countries: places[.countries]?.chips.first.map { "chip:\($0.id)" }
        case .regions: places[.regions]?.chips.first.map { "chip:\($0.id)" }
        case .withoutCountry: places[.withoutCountry]?.chips.first.map { "chip:\($0.id)" }
        case .adult: places[.adult]?.chips.first.map { "chip:\($0.id)" }
        }
    }

    /// One section: its label at the left, level with its first row, its rows or chips in a column beside it, and a hairline above
    /// every section after the first.
    private func sectionRow(
        _ section: LiveTVGlassLineupSection, isFirst: Bool, places: [LiveTVLineupSection.Kind: LiveTVLineupSection]
    ) -> some View {
        let firstHeight: CGFloat = switch section {
        case .providers, .logosAndGuide: Layout.rowHeight
        case .alwaysKeep: LiveTVGlassLineupText.keepRows[0].height
        default: Layout.chipHeight
        }
        return HStack(alignment: .top, spacing: 0) {
            Text(LiveTVGlassLineupText.title(of: section))
                .font(.system(size: Layout.labelSize, weight: .semibold))
                .foregroundStyle(LiveTVGlassLineupInk.secondary)
                .lineLimit(2)
                .frame(width: Layout.labelColumn - 20, height: firstHeight, alignment: .leading)
                .padding(.trailing, 20)
            content(of: section, places: places)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Layout.padding)
        .padding(.top, isFirst ? 0 : Layout.sectionGap)
        .overlay(alignment: .top) {
            if !isFirst {
                Rectangle().fill(LiveTVGlassLineupInk.hairline).frame(height: 1)
                    .padding(.horizontal, Layout.padding).padding(.top, Layout.sectionGap / 2)
            }
        }
    }

    @ViewBuilder
    private func content(of section: LiveTVGlassLineupSection, places: [LiveTVLineupSection.Kind: LiveTVLineupSection]) -> some View {
        switch section {
        case .providers: playsFirst
        case .logosAndGuide:
            VStack(spacing: Layout.rowGap) {
                ForEach(LiveTVSourcePriorityKind.allCases, id: \.self) { kind in
                    Button { open(kind) } label: {
                        LiveTVGlassLineupRowLabel(
                            title: LiveTVGlassLineupText.pageTitle(kind),
                            subtitle: LiveTVGlassLineupText.sourceSummary(state.sourceEntries(kind)), showsChevron: true)
                    }
                    .buttonStyle(LiveTVGlassButtonStyle())
                    .focusEffectDisabled()
                    .focused($focusedKey, equals: "nav:\(kind.rawValue)")
                }
            }
        case .countries, .regions, .withoutCountry, .adult:
            let kind: LiveTVLineupSection.Kind = switch section {
            case .countries: .countries
            case .regions: .regions
            case .withoutCountry: .withoutCountry
            default: .adult
            }
            VStack(alignment: .leading, spacing: 0) {
                LiveTVGlassLineupTagFlow {
                    ForEach(places[kind]?.chips ?? []) { chip in
                        Button { state.toggle(chip) } label: {
                            LiveTVGlassLineupTagLabel(
                                title: chip.title, count: chip.count.formatted(),
                                leadingSymbol: chip.kind == .adult ? "lock.fill" : nil, isOn: chip.isOn)
                        }
                        .buttonStyle(LiveTVGlassButtonStyle())
                        .focusEffectDisabled()
                        .focused($focusedKey, equals: "chip:\(chip.id)")
                        .accessibilityAddTraits(chip.isOn ? .isSelected : [])
                    }
                }
                .padding(.leading, -Layout.chipInset)
                if section == .withoutCountry { note(LiveTVGlassLineupText.withoutCountryNote) }
                if section == .adult { note(LiveTVGlassLineupText.adultNote) }
            }
        case .alwaysKeep:
            VStack(spacing: Layout.rowGap) {
                ForEach(LiveTVGlassLineupText.keepRows, id: \.keep) { row in
                    Button { state.toggleKeep(row.keep) } label: {
                        LiveTVGlassLineupRowLabel(
                            title: row.title, subtitle: row.note,
                            value: state.isOn(row.keep) ? LiveTVGlassLineupText.on : LiveTVGlassLineupText.off)
                    }
                    .buttonStyle(LiveTVGlassButtonStyle())
                    .focusEffectDisabled()
                    .focused($focusedKey, equals: "keep:\(row.keep.rawValue)")
                    .accessibilityAddTraits(state.isOn(row.keep) ? .isSelected : [])
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Layout.noteSize, weight: .medium))
            .foregroundStyle(LiveTVGlassLineupInk.secondary)
            .lineSpacing(Layout.noteLineHeight - Layout.noteSize * 1.2)
            .padding(.top, Layout.rowGap + 2)
    }

    /// Plays First: Select steps through each provider by name, Round Robin and Best Quality.
    private var playsFirst: some View {
        let ids = state.enabledProviderIDs
        let names = Dictionary(uniqueKeysWithValues: state.providers.map { ($0.id, $0.name) })
        let providerName: (String) -> String = { names[$0] ?? $0 }
        let providerNames = ids.map(providerName)
        let choice = state.playsFirstChoice
        return VStack(alignment: .leading, spacing: 0) {
            Button { state.advancePlaysFirst() } label: {
                LiveTVGlassLineupRowLabel(
                    title: LiveTVGlassLineupText.playsFirst,
                    subtitle: LiveTVGlassLineupText.playsFirstSubtitle(providerNames: providerNames),
                    value: LiveTVGlassLineupText.playsFirstValue(choice, providerName: providerName))
            }
            .buttonStyle(LiveTVGlassButtonStyle())
            .focusEffectDisabled()
            .focused($focusedKey, equals: "plays")
            note(LiveTVGlassLineupText.playsFirstNote(choice, providerNames: providerNames, providerName: providerName))
        }
    }
}

// MARK: Logo Sources and Guide Sources

/// The sources in order, a row each (its place, its name, On/Off), Reset to Default Order, then what the order means. Select turns a
/// source on or off; holding Select picks it up, then ↑ ↓ move it a place, Select puts it down and Back puts it back.
private struct LiveTVGlassLineupSourcesPage: View {
    typealias Layout = LiveTVGlassLineupMetrics

    let state: LiveTVLineupState
    let kind: LiveTVSourcePriorityKind
    @Binding var moving: (id: String, was: [LiveTVSourcePriority.Entry])?
    @FocusState private var focusedKey: String?
    /// Holding Select picks a source up; the release that follows must not also count as a press.
    @State private var pickedUpByHold = false
    @State private var swallowPressUntil = Date.distantPast

    var body: some View {
        let entries = state.sourceEntries(kind)
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    row(entry, position: index + 1, count: entries.count)
                        .padding(.bottom, Layout.sourceRowGap)
                }
                Button { state.resetSourceOrder(kind) } label: {
                    LiveTVGlassLineupResetLabel(isDimmed: state.isDefaultSourceOrder(kind))
                }
                .buttonStyle(LiveTVGlassButtonStyle())
                .focusEffectDisabled()
                .focused($focusedKey, equals: "reset")
                .disabled(moving != nil)
                .padding(.top, 10)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(LiveTVGlassLineupText.sourceNotes(kind, moving: moving.map { LiveTVGlassLineupText.sourceName($0.id) }).enumerated()), id: \.offset) { _, text in
                        Text(text)
                            .font(.system(size: Layout.noteSize, weight: .medium))
                            .foregroundStyle(LiveTVGlassLineupInk.secondary)
                            .lineSpacing(Layout.noteLineHeight - Layout.noteSize * 1.2)
                    }
                }
                .padding(.top, 26)
            }
            .padding(.horizontal, Layout.padding)
            .padding(.top, 10)
            .padding(.bottom, Layout.bottomFade + 12)
        }
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Layout.bottomFade)
            }
        }
        .onAppear { if focusedKey == nil { focusedKey = entries.first.map { "source:\($0.id)" } } }
    }

    private func row(_ entry: LiveTVSourcePriority.Entry, position: Int, count: Int) -> some View {
        let isMoving = moving?.id == entry.id
        return Button {
            if Date() < swallowPressUntil { return }
            if isMoving {
                moving = nil
            } else {
                state.toggleSource(kind, id: entry.id)
            }
        } label: {
            LiveTVGlassLineupSourceLabel(
                position: position, name: LiveTVGlassLineupText.sourceName(entry.id),
                count: LiveTVGlassLineupText.sourceCount(kind, id: entry.id, counts: state.sourceCounts), isOn: entry.isOn,
                isMoving: isMoving, canMoveUp: position > 1, canMoveDown: position < count)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .focused($focusedKey, equals: "source:\(entry.id)")
        // While one is picked up nothing else can take focus, so ↑ ↓ reach the picked-up row only.
        .focusable(moving == nil || isMoving)
        .onLongPressGesture(minimumDuration: 0.6, perform: {
            guard moving == nil else { return }
            pickedUpByHold = true
            moving = (entry.id, state.sourceEntries(kind))
        }, onPressingChanged: { pressing in
            if !pressing, pickedUpByHold {
                pickedUpByHold = false
                swallowPressUntil = Date().addingTimeInterval(0.4)
            }
        })
        .onMoveCommand { direction in
            guard isMoving else { return }
            switch direction {
            case .up: state.moveSource(kind, id: entry.id, by: -1)
            case .down: state.moveSource(kind, id: entry.id, by: 1)
            default: break
            }
        }
        .accessibilityValue(entry.isOn ? LiveTVGlassLineupText.on : LiveTVGlassLineupText.off)
    }
}

private struct LiveTVGlassLineupSourceLabel: View {
    typealias Layout = LiveTVGlassLineupMetrics
    let position: Int
    let name: String
    let count: String?
    let isOn: Bool
    let isMoving: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let lit = isFocused || isMoving
        HStack(spacing: 20) {
            Text("\(position)").font(.system(size: Layout.fontSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(lit ? Color.black.opacity(0.55) : Color.white.opacity(0.5))
                .frame(width: 30)
            Text(name).font(.system(size: Layout.fontSize, weight: .semibold)).lineLimit(1)
            if let count {
                Text(count).font(.system(size: Layout.sublabelSize, weight: .medium).monospacedDigit())
                    .foregroundStyle(lit ? Color.black.opacity(0.5) : Color.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isMoving {
                VStack(spacing: 0) {
                    Image(systemName: "chevron.up").opacity(canMoveUp ? 1 : 0.22)
                    Image(systemName: "chevron.down").opacity(canMoveDown ? 1 : 0.22)
                }
                .font(.system(size: Layout.fontSize * 0.8, weight: .heavy))
                .foregroundStyle(Color.black.opacity(0.72))
                .frame(width: Layout.fontSize * 2.4, alignment: .trailing)
            } else {
                Text(isOn ? LiveTVGlassLineupText.on : LiveTVGlassLineupText.off)
                    .font(.system(size: Layout.fontSize, weight: .medium))
                    .foregroundStyle(lit ? Color.black.opacity(0.55) : Color.white.opacity(0.55))
                    .frame(width: Layout.fontSize * 2.4, alignment: .trailing)
            }
        }
        .foregroundStyle(lit ? LiveTVGlassInk.focusedInk : .white)
        .opacity(isOn || lit ? 1 : 0.42)
        .padding(.horizontal, Layout.fontSize * 1.1)
        .frame(maxWidth: .infinity)
        .frame(height: Layout.sourceRowHeight)
        .background {
            RoundedRectangle(cornerRadius: Layout.rowRadius, style: .continuous)
                .fill(lit ? LiveTVGlassInk.focusedFill : LiveTVGlassLineupInk.rowFill)
                .shadow(color: .black.opacity(lit ? 0.6 : 0), radius: 15, x: 0, y: 14)
        }
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

private struct LiveTVGlassLineupResetLabel: View {
    typealias Layout = LiveTVGlassLineupMetrics
    let isDimmed: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        Text(LiveTVGlassLineupText.resetOrder)
            .font(.system(size: Layout.fontSize, weight: .semibold))
            .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : (isDimmed ? LiveTVGlassLineupInk.offInk : LiveTVGlassLineupInk.restingInk))
            .padding(.horizontal, 26)
            .frame(height: Layout.chipHeight)
            .background {
                if isFocused {
                    RoundedRectangle(cornerRadius: Layout.fontSize * Layout.focusRadiusFactor, style: .continuous).fill(LiveTVGlassInk.focusedFill)
                } else {
                    Capsule().fill(isDimmed ? LiveTVGlassLineupInk.offFill : LiveTVGlassLineupInk.rowFill)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}
#endif
