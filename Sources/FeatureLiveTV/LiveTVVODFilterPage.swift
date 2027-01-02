import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

#if os(tvOS)
struct LiveTVVODFilterPage: View {
    @State private var state: LiveTVVODFilterState
    let canManage: @MainActor () -> Bool
    @SettingsPageDismiss private var dismiss

    init(
        model: LiveTVVODFilterModel,
        accountID: String,
        sourceName: String,
        canManage: @escaping @MainActor () -> Bool
    ) {
        _state = State(initialValue: model.makeState(accountID: accountID, sourceName: sourceName))
        self.canManage = canManage
    }

    var body: some View {
        GeometryReader { proxy in
            let margin = LiveTVGlassTagSheetMetrics.margin
            LiveTVGlassVODFilterSheet(
                state: state,
                size: CGSize(width: proxy.size.width - 2 * margin, height: proxy.size.height - 2 * margin),
                onApply: {
                    guard canManage() else { return }
                    _ = state.apply()
                    dismiss()
                },
                onBack: { dismiss() }
            )
            .offset(x: margin, y: margin)
        }
        .ignoresSafeArea()
        .onAppear { state.beginEditing() }
        .task { await state.loadInventory() }
    }
}

private struct LiveTVGlassVODFilterSheet: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics
    typealias Layout = LiveTVGlassLineupMetrics

    let state: LiveTVVODFilterState
    let size: CGSize
    let onApply: () -> Void
    let onBack: () -> Void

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
            Text("Only these countries, languages, and groups are shown in Libraries and Search.")
                .font(PlozzTypography.font(size: Layout.subtitleSize, weight: .regular))
                .foregroundStyle(LiveTVGlassInk.menuSecondary)
                .lineLimit(1)
                .frame(width: size.width - 2 * Metrics.padding, alignment: .leading)
                .offset(x: Metrics.padding, y: Layout.subtitleTop)
            searchField
                .frame(width: Metrics.searchWidth, height: Metrics.chipHeight)
                .frame(width: size.width - 2 * Metrics.padding, alignment: .leading)
                .focusSection()
                .offset(x: Metrics.padding, y: Layout.fixedRowTop)
            LiveTVGlassVODFilterChips(state: state, query: query)
                .frame(width: size.width, height: size.height - Layout.fixedHeight)
                .focusSection()
                .offset(y: Layout.fixedHeight)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .liveTVGlassSurface(cornerRadius: Metrics.cornerRadius)
        .focusSection()
        .onExitCommand { TVBackConsumption.closePanel("vodFilterSheet") { onBack() } }
        .alert("Find a country or language", isPresented: $isAskingForQuery) {
            TextField(text: $alertText) { Text("Find a country or language") }
            Button("Find") { query = alertText.trimmingCharacters(in: .whitespacesAndNewlines) }
            Button("Clear", role: .destructive) { query = "" }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var titleRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 20) {
                Text("Movies & TV Shows")
                    .font(PlozzTypography.font(size: Metrics.titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if state.isLoadingInventory, state.totalCount == 0 {
                    Text("Loading catalog…")
                        .font(PlozzTypography.font(size: Metrics.noteSize, weight: .regular))
                        .foregroundStyle(LiveTVGlassInk.menuSecondary)
                        .lineLimit(1)
                        .fixedSize()
                } else if state.totalCount > 0 {
                    Text("\(state.draftCount.formatted(.number.locale(locale))) of \(state.totalCount.formatted(.number.locale(locale))) titles")
                        .font(PlozzTypography.font(size: Metrics.noteSize, weight: .regular).monospacedDigit())
                        .foregroundStyle(LiveTVGlassInk.menuSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.trailing, 24)
            Button { if state.hasChanges { onApply() } } label: {
                LiveTVGlassSheetButtonLabel(
                    title: Text("Apply"), isPrimary: state.hasChanges, isDisabled: !state.hasChanges
                )
            }
            .buttonStyle(LiveTVGlassButtonStyle())
            .focusEffectDisabled()
            .focused($focus, equals: .apply)
            .accessibilityIdentifier("live-tv-vod-filter-apply")
        }
        .frame(width: size.width - 2 * Metrics.padding, height: Metrics.chipHeight, alignment: .leading)
        .offset(y: -2)
        .focusSection()
    }

    private var searchField: some View {
        Button {
            alertText = query
            isAskingForQuery = true
        } label: {
            LiveTVGlassSheetFieldLabel(
                text: query, isPlaceholder: query.isEmpty,
                placeholder: "Find a country or language", symbol: .search
            )
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .search)
        .onMoveCommand { if $0 == .up { focus = .apply } }
        .accessibilityLabel(Text("Find a country or language"))
        .accessibilityValue(query)
    }
}

private struct LiveTVGlassVODFilterChips: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics
    typealias Layout = LiveTVGlassLineupMetrics
    typealias Columns = LiveTVGlassTagSheetMetrics

    let state: LiveTVVODFilterState
    let query: String
    @FocusState private var focusedKey: String?
    @State private var isAskingForPIN = false
    @State private var pinError: LocalizedStringResource?
    @Environment(\.locale) private var locale

    var body: some View {
        let sections = state.sections(query: query, locale: locale)
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if state.storeFailed {
                    InlineErrorMessage(Text("That filter couldn't be saved. Please try again."))
                        .padding(.bottom, 16)
                }
                if state.inventoryFailed, state.totalCount == 0 {
                    InlineErrorMessage(Text("Movies and TV shows couldn't be loaded for this source."))
                        .padding(.bottom, 16)
                }
                if state.isLoadingInventory, sections.isEmpty {
                    ProgressView("Loading movies and TV shows")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 24)
                } else if sections.isEmpty {
                    let message: LocalizedStringResource = query.trimmingCharacters(in: .whitespaces).isEmpty
                        ? "This provider has no movies or TV shows."
                        : "No countries or languages match “\(query)”"
                    Text(message)
                        .font(PlozzTypography.font(size: Columns.labelSize, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(height: Metrics.chipHeight, alignment: .leading)
                } else {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        row(Text(verbatim: section.title), first: index == 0, height: Metrics.chipHeight) {
                            LiveTVGlassFlowLayout(spacing: Layout.wordGap, lineSpacing: Layout.lineGap) {
                                ForEach(section.chips) { chip in
                                    Button { select(chip) } label: {
                                        LiveTVGlassTagWordLabel(
                                            title: chip.title, query: query, isPicked: chip.isOn,
                                            count: chip.count.formatted(),
                                            trailingSymbol: chip.kind == .adult ? "lock.fill" : nil
                                        )
                                    }
                                    .buttonStyle(LiveTVGlassButtonStyle())
                                    .focusEffectDisabled()
                                    .focused($focusedKey, equals: "\(section.id):\(chip.id)")
                                    .accessibilityAddTraits(chip.isOn ? .isSelected : [])
                                }
                            }
                            .padding(.horizontal, -Columns.tagPadding)
                            if section.kind == .withoutCountry {
                                note("Kept unless you turn them off — untagged and 4K categories are here.")
                            }
                            if section.kind == .adult {
                                note(adultNote)
                            }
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
        .plozzSheet(isPresented: $isAskingForPIN) { pinPrompt }
        .onAppear {
            if focusedKey == nil, let section = sections.first, let chip = section.chips.first {
                focusedKey = "\(section.id):\(chip.id)"
            }
        }
        .onChange(of: state.totalCount) { _, _ in
            if focusedKey == nil, let section = sections.first, let chip = section.chips.first {
                focusedKey = "\(section.id):\(chip.id)"
            }
        }
    }

    private var adultNote: LocalizedStringResource {
        state.adultAccess()?.status == .needsParentalPIN
            ? LiveTVGlassLineupText.adultNeedsPINNote
            : "Hide or show 18+ movies and TV shows from this provider."
    }

    private func select(_ chip: LiveTVLineupChip) {
        if chip.kind == .adult, !chip.isOn, let access = state.adultAccess() {
            guard access.status == .available else { return }
            pinError = nil
            isAskingForPIN = true
            return
        }
        state.toggle(chip)
    }

    private var pinPrompt: some View {
        PINEntryScaffold(
            title: KidsProfileCopy.parentalPINEnter,
            name: Text(KidsProfileCopy.parentalPIN),
            errorMessage: pinError,
            onSubmit: { pin in
                if state.turnOnAdult(parentalPIN: pin) || state.adultAccess()?.status != .available {
                    isAskingForPIN = false
                } else {
                    pinError = ProfileLockCopy.incorrectPIN
                }
            },
            onCancel: {
                TVBackConsumption.consume()
                isAskingForPIN = false
            }
        ) {
            PINBadge {
                Image(systemName: "figure.and.child.holdinghands")
                    .font(PlozzTypography.font(size: PINLayout.badgeSize * 0.45, weight: .semibold))
            }
        }
    }

    private func row<Content: View>(
        _ title: Text, first: Bool, height: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            title
                .font(PlozzTypography.font(size: Columns.labelSize, weight: .semibold))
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
            .font(PlozzTypography.font(size: Layout.sublabelSize, weight: .regular))
            .foregroundStyle(LiveTVGlassInk.menuSecondary)
    }
}
#else
struct LiveTVVODFilterPage: View {
    @State private var state: LiveTVVODFilterState
    @State private var query = ""
    let canManage: @MainActor () -> Bool
    @Environment(\.locale) private var locale

    init(
        model: LiveTVVODFilterModel,
        accountID: String,
        sourceName: String,
        canManage: @escaping @MainActor () -> Bool
    ) {
        _state = State(initialValue: model.makeState(accountID: accountID, sourceName: sourceName))
        self.canManage = canManage
    }

    var body: some View {
        let sections = state.sections(query: query, locale: locale)
        LiveTVSettingsPage(title: "Movies & TV Shows") {
            if state.storeFailed {
                InlineErrorMessage(Text("That filter couldn't be saved. Please try again."))
            }
            if state.inventoryFailed, state.totalCount == 0 {
                InlineErrorMessage(Text("Movies and TV shows couldn't be loaded for this source."))
            }
            SettingsSectionGroup {
                TextField("Find a country or language", text: $query)
                    .autocorrectionDisabled()
                if state.totalCount > 0 {
                    Text("\(state.draftCount.formatted(.number.locale(locale))) of \(state.totalCount.formatted(.number.locale(locale))) titles")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if state.isLoadingInventory, sections.isEmpty {
                ProgressView("Loading movies and TV shows")
            } else if sections.isEmpty {
                ContentUnavailableView(
                    query.trimmingCharacters(in: .whitespaces).isEmpty
                        ? "No movies or TV shows"
                        : "No matching countries or languages",
                    systemImage: "film"
                )
            } else {
                ForEach(sections) { section in
                    SettingsSectionGroup(section.title) {
                        ForEach(section.chips) { chip in
                            Toggle(isOn: Binding(
                                get: { chip.isOn },
                                set: { _ in
                                    guard canManage() else { return }
                                    state.toggle(chip)
                                    _ = state.apply()
                                }
                            )) {
                                HStack {
                                    Text(verbatim: chip.title)
                                    Spacer()
                                    Text(chip.count, format: .number)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { state.beginEditing() }
        .task { await state.loadInventory() }
    }
}
#endif
