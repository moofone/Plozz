#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

typealias PrototypeBrowseFocus = LiveTVGuideFocusTarget

/// What the menu row asks the guide to focus when focus leaves it downward (R4/R6).
enum PrototypeGuidePlateRequest: Equatable {
    /// The guide item focus came from if it is still on screen, else the first visible row's plate.
    case lastFocusedItem
    /// The first visible row's plate.
    case firstVisibleRow
}

#if DEBUG && (os(tvOS) || os(iOS))
/// Installed only by the app-hosted navigation profiler, never by the product app.
@MainActor enum GuideNavigationProfileHook {
    static var focus: ((LiveTVGuideFocusTarget) -> Void)?
    static var verticalRoute: ((String) -> Void)?
}
#endif

/// The guide rows whose content is on screen. A recycled native guide cell can show a row in its new cell before the
/// old cell reports that row gone, so each row is counted: it stays mounted until every appearance has gone.
struct PrototypeMountedRows: Equatable {
    private var counts: [LiveTVGuideRowID: Int] = [:]

    func contains(_ row: LiveTVGuideRowID) -> Bool { counts[row] != nil }

    mutating func insert(_ row: LiveTVGuideRowID) { counts[row, default: 0] += 1 }

    mutating func remove(_ row: LiveTVGuideRowID) {
        guard let count = counts[row] else { return }
        counts[row] = count > 1 ? count - 1 : nil
    }
}

struct PrototypeBrowser: View {
    let model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    /// Says a selected Smart Guide's country is not in My Channels (shown when the filter matches nothing).
    var lineupNotice: LocalizedStringResource?
    /// The focused channel, row and programme. Not a binding: a binding is a dynamic property, so every Up/Down that set it
    /// re-ran this body (and again at the next press, which then dropped a frame) though nothing it draws had changed.
    let selection: LiveTVGuideHeroSelection
    @Binding var railActive: Bool
    @Binding var hasFocus: Bool
    let topRequest: Int
    /// False when a new top request must not take focus into the guide (a filter chosen from the list leaves it on the heading).
    var topRequestMovesFocus = true
    let nowRequest: Int
    @Binding var guideOffset: TimeInterval
    @Binding var timeAnchor: Date
    @Binding var timelineOffset: CGFloat
    let restoreFocusRequest: Int
    let isPresented: Bool
    let isRestoringFocus: Bool
    let restoresPlaybackFocus: Bool
    var guideFocusMayScroll = true
    let watchOrigin: LiveTVGuideRowID?
    let focusRestored: (Int) -> Void
    let tune: (LiveTVGuideRowID) -> Void
    let details: (LiveTVPrototypeProgram) -> Void
    let openControls: () -> Void
    let openSources: () -> Void
    let openGuideTime: () -> Void
    let openToolbar: (() -> Void)?
    let isLoading: Bool
    let loadFailed: Bool
    let reload: () -> Void
    var openChannelManagement: (() -> Void)?
    var hideChannel: ((LiveTVPrototypeChannel, LiveTVGuideRowID) -> Void)?
    var selectionAction: LocalizedStringResource?
    var selectedChannelIDs: Set<String> = []
    var libraryCatalog: PrototypeLibraryCatalogRevision?
    var loadLibraryGuide: ((Set<String>, DateInterval) -> Void)?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var leadingExit: (() -> Void)?
    /// Up from the list's first row: the menu row's heading (G4).
    var topExit: (() -> Void)?
    var plateRequest: Binding<PrototypeGuidePlateRequest?>?
    var isEmbeddedInPlayer = false
    var previewChannel: ((LiveTVGuideRowID) -> Void)?
    /// tvOS Liquid Glass presentation hooks. With either set, the plate's `Menu`
    /// and the cells' `.contextMenu` are not attached; nil keeps them.
    /// Plate Select.
    var onChannelSelect: ((LiveTVPrototypeChannel) -> Void)?
    /// Select held on a cell, with the cell's screen frame (`nil` programme on a gap).
    var onProgramHold: ((LiveTVPrototypeChannel, LiveTVPrototypeProgram?, CGRect) -> Void)?
    /// Select on a programme that starts later (G7): the viewer's reminder for it. Nil keeps Select opening the programme's details.
    var onProgramRemind: ((LiveTVPrototypeChannel, LiveTVPrototypeProgram) -> Void)?
    /// The guide's top visible row. Only the listings loads (`PrototypeGuideLoads`) observe it on tvOS: when the browser
    /// read it, every row the list scrolled re-ran this whole body, at rest between presses or mid-press.
    @State private var viewport = PrototypeGuideViewport()
    @State private var pendingFocus: PrototypeBrowseFocus?
    @State private var restorationFallback: PrototypeBrowseFocus?
    @State private var verticalFade = PrototypeScrollFade()
    /// The remembered and the confirmed cell, kept outside SwiftUI state: a move inside the guide changes them but nothing
    /// this body draws, so writing them must not re-run it (see `confirmFocus`). Other writes bump `focusEpoch`.
    @State private var focusMemory = PrototypeBrowseFocusMemory()
    @State private var focusEpoch = 0
    @State private var mountedRows = PrototypeMountedRows()
    @State private var restrictDirectionalEntry = true
    @State private var guideHours = Self.initialGuideHours
    @State private var guideWidth: CGFloat = 0
    @State private var timeline = PrototypeTimelineScroll()
    @State private var appliedPreparationRevision = 0
    @Environment(LiveTVGuidePreparationModel.self) private var guidePreparation: LiveTVGuidePreparationModel?
    #if os(tvOS) || os(iOS)
    @State private var nativeScroll = PrototypeGuideScrollController()
    @State private var browsesTimeline = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var timelineJump: PrototypeGuideTimelineJump?
    @Environment(\.prototypeGuideSheetPlan) private var sheetPlan
    @ScaledMetric(relativeTo: .subheadline) private var nativeRowHeight = PrototypeLayout.rowHeight
    @Environment(\.displayScale) private var displayScale
    #if os(iOS)
    /// The height the row list is offered (`PrototypeWholeGuideRows`): a tablet's rows grow to fill it with the TV's row count.
    @State private var guideListRoom: CGFloat = 0
    #endif
    /// The glass rows are UIKit (`PrototypeGuideGlassRow`): focus moves into them through the list, not `@FocusState`.
    @FocusState private var nativeListFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var scaledGlassFontSize = PrototypeLayout.guideFontSize
    @Environment(\.liveTVGuideDensity) private var guideDensity
    private var glassFontSize: CGFloat { guideDensity.cellFontSize(scaledGlassFontSize) }
    @Environment(\.themePalette) private var palette
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.calendar) private var calendar
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.prototypeGuideAnimationsPaused) private var animationsPaused
    @Environment(\.liveTVGuideStationMarks) private var stationMarks
    @Environment(\.renameGuideChannel) private var renameChannel
    @Environment(\.changeChannelLogo) private var changeLogo

    /// One row and the gap under it, as the list lays rows out. On the glass sheet it is the sheet's own pitch, so the
    /// sheet and the list can never disagree about where a row ends.
    private func rowPitch(width: CGFloat) -> CGFloat {
        sheetPlan?.rowPitch ?? PrototypeLayout.pixelAligned(guideRowHeight(width: width), scale: displayScale) + PrototypeLayout.rowGap
    }

    /// Takes the list's room on a tablet, whose rows fill it (`guideRowHeight`); nothing elsewhere, so the room never
    /// re-renders a guide whose rows don't depend on it.
    private var roomChanged: ((CGFloat) -> Void)? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .pad else { return nil }
        let room = $guideListRoom
        return { height in
            // Whole points: a sub-point wobble while the page settles would rebuild every row for nothing.
            let rounded = height.rounded(.down)
            if room.wrappedValue != rounded { room.wrappedValue = rounded }
        }
        #else
        return nil
        #endif
    }

    /// The height the list draws a row at: the layout's (larger text scales it), and on a tablet at least the height that
    /// shows the TV guide's row count in the list's room (`PrototypeLayout.touchRowHeight(filling:)`).
    private func guideRowHeight(width: CGFloat) -> CGFloat {
        let scaled = PrototypeLayout.rowHeight(for: width, scaledHeight: nativeRowHeight)
        #if os(iOS)
        return max(scaled, PrototypeLayout.touchRowHeight(filling: guideListRoom, width: width, scale: displayScale))
        #else
        return scaled
        #endif
    }
    #endif
    @FocusState private var focused: PrototypeBrowseFocus?
    @FocusState private var recoveryFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var lastFocused: PrototypeBrowseFocus? {
        get { focusMemory.lastFocused }
        nonmutating set { focusMemory.lastFocused = newValue; focusEpoch &+= 1 }
    }

    private var confirmedFocus: PrototypeBrowseFocus? {
        get { focusMemory.confirmedFocus }
        nonmutating set { focusMemory.confirmedFocus = newValue; focusEpoch &+= 1 }
    }

    /// The selection as this body reads it. While the guide holds focus its own moves set it, and they change nothing drawn
    /// here, so it is read untracked; otherwise (the screen selecting a row, say) it is tracked and redraws.
    private var selectedID: String? {
        get { focusMemory.confirmedFocus == nil ? selection.channelID : selection.untracked.channelID }
        nonmutating set { selection.setChannel(newValue) }
    }

    private var selectedRowID: LiveTVGuideRowID? {
        get { focusMemory.confirmedFocus == nil ? selection.rowID : selection.untracked.rowID }
        nonmutating set { selection.setRow(newValue) }
    }

    private var focusedProgram: LiveTVPrototypeProgram? {
        get { selection.untracked.program }
        nonmutating set { selection.setProgram(newValue) }
    }

    /// The listings to load for the guide scrolled to `top`. Runs in `PrototypeGuideLoads`' body, so everything read
    /// from this view's environment (`active`, `preparationRevision`) is read here in the browser's body and passed in.
    private func loadRequests(active: Bool, preparationRevision: Int) -> (LiveTVGuideRowID?) -> PrototypeGuideLoads.Requests {
        { top in
            .init(
                server: guideOpenTraced("browse.serverGuideRequest") { serverGuideRequest(top: top, active: active) }
                    .map { .init(window: $0, preparationRevision: preparationRevision) },
                cached: cachedGuideRequest(top: top, active: active),
                library: libraryGuideRequest(top: top, active: active))
        }
    }

    var body: some View {
        let _ = focusEpoch
        GeometryReader { geometry in
            let focusReturnTarget = returnTarget
            VStack(spacing: PrototypeLayout.rulerGap) {
                if !guideOpenTraced("browse.guideChannels", { model.guideChannels.isEmpty }) || isLoading {
                    if geometry.size.width > 0 {
                        #if os(tvOS)
                        // Drawn by UIKit and moved by the timeline directly: a page move renders nothing in SwiftUI.
                        PrototypeGuideRuler(
                            timeline: timeline, start: guideStart, now: model.now, width: geometry.size.width,
                            tickAnchor: timelineOffset, span: guideSpan, isLoading: isLoading)
                        .prototypeFocusGate(railActive || isRestoringFocus)
                        #else
                        PrototypeTimelineReader(timeline: timeline) { offset, shiftAnimation in
                            PrototypeTimeRuler(
                                start: guideStart, now: model.now, width: geometry.size.width,
                                timelineOffset: offset, tickAnchor: timelineOffset, shiftAnimation: shiftAnimation,
                                section: currentSection, showsNowMarker: !isLoading, isLoading: isLoading, span: guideSpan
                            )
                        }
                        .prototypeFocusGate(railActive || isRestoringFocus)
                        #endif
                    } else {
                        PrototypeGuideSectionLabel(section: currentSection)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if isLoading {
                    PrototypeGuideSkeletonRows(width: geometry.size.width)
                        .overlay { PrototypeGuideLoadingStatus(preparation: guidePreparation?.notificationStatus) }
                } else if model.channels.isEmpty && loadFailed {
                    ContentUnavailableView {
                        Label("Channels unavailable", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("Check your connection or open TV Sources to review what needs attention.")
                    } actions: {
                        Button("Retry", action: reload).buttonStyle(PrototypeButtonStyle())
                            .focused($recoveryFocused)
                        Button(action: openSources) { Text(SettingsCopy.tvSources) }
                            .buttonStyle(PrototypeButtonStyle())
                    }
                } else if model.channels.isEmpty {
                    ContentUnavailableView {
                        Label("No channels available", systemImage: "antenna.radiowaves.left.and.right")
                    } description: {
                        Text("Your enabled sources haven't provided any channels. Open TV Sources to check their status or add another source.")
                    } actions: {
                        Button("Refresh channels", action: reload).buttonStyle(PrototypeButtonStyle())
                            .focused($recoveryFocused)
                        Button(action: openSources) { Text(SettingsCopy.tvSources) }
                            .buttonStyle(PrototypeButtonStyle())
                    }
                } else if allChannelsHidden {
                    ContentUnavailableView {
                        Label("All channels are hidden", systemImage: "eye.slash")
                    } description: {
                        Text("Your channels are still saved. Show Hidden Channels to bring them back.")
                    } actions: {
                        if let openChannelManagement {
                            Button("Show Hidden Channels", action: openChannelManagement)
                                .buttonStyle(PrototypeButtonStyle())
                                .focused($recoveryFocused)
                        }
                    }
                } else if model.guideChannels.isEmpty, model.searchGuide?.isComplete ?? true {
                    // A search guide lists channels airing a match even when no channel's name matches the words, so only
                    // an empty guide (not an empty name match) has nothing to show.
                    ContentUnavailableView {
                        if model.guideOnly && imports.guidePhase == .loading {
                            Label("Loading guide listings", systemImage: "calendar")
                        } else {
                            Label("No matching channels", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    } description: {
                        if model.guideOnly && imports.guidePhase == .loading {
                            Text("Matching channels appear as each guide source loads. Clear filters to browse all channels now.")
                        } else if let lineupNotice {
                            Text(lineupNotice)
                        } else {
                            Text("Try another search or clear your filters.")
                        }
                    } actions: {
                        Button("Clear filters") { model.resetFilters() }
                            .buttonStyle(PrototypeButtonStyle(surface: .guide))
                            .focusEffectDisabled()
                    }
                } else {
                    #if os(tvOS) || os(iOS)
                    let gatesFocus = (railActive && restrictDirectionalEntry)
                        || isRestoringFocus || requiresContentFocusHandoff
                    #if os(tvOS)
                    let directional = !gatesFocus && !voiceOver
                    #else
                    // Touch has no Up/Down/Left/Right: the remote's focus handoffs stay off.
                    let directional = false
                    #endif
                    let plateDirectional = directional && plateRequest != nil
                    PrototypeNativeGuideList(
                        rows: guideOpenTraced("browse.guideRowIDs") { model.guideRowIDs },
                        rowHeight: rowPitch(width: geometry.size.width),
                        // The tvOS guide draws no section labels, so sections take no height.
                        sectionHeight: 0,
                        scrollController: nativeScroll,
                        scrolled: { row, offset in
                            if scrollID != row { scrollID = row }
                            let fade = PrototypeScrollFade(before: offset)
                            if verticalFade != fade { verticalFade = fade }
                        },
                        viewportChanged: isEmbeddedInPlayer ? nil : { row, relativeOffset in
                            imports.noteGuideViewport(anchor: row, relativeOffset: Double(relativeOffset))
                        },
                        initialViewport: isEmbeddedInPlayer ? nil : imports.restoredGuideViewport.map {
                            PrototypeGuideListViewport(row: $0.anchor, relativeOffset: CGFloat($0.relativeOffset))
                        },
                        revision: { nativeRowRevision($0, width: geometry.size.width, gatesFocus: gatesFocus,
                                                       returnTarget: focusReturnTarget) },
                        leadingExit: directional ? leadingExit : nil,
                        topExit: directional ? topExit : nil,
                        focusNow: plateDirectional ? focusNowOnRow : nil,
                        nowTimelineX: plateDirectional ? nowTimelineX : nil,
                        isAtNowBoundary: plateDirectional ? isAtNowBoundary : nil,
                        focusChannel: focusChannelPlate,
                        focusEarlierSlot: plateDirectional ? focusEarlierSlot : nil,
                        didBrowseHorizontally: { if !browsesTimeline { browsesTimeline = true } },
                        focusAdjacentCurrent: !browsesTimeline && directional ? focusCurrentRow : nil,
                        focusAcceleratedRow: directional ? focusCurrentRow : nil,
                        hasProgrammePlane: { row in
                            !model.programs(for: row.channelID, from: guideStart, hours: guideHours).isEmpty
                        },
                        timelineWidth: PrototypeLayout.timelineContentWidth(for: geometry.size.width, span: guideSpan),
                        pinnedWidth: PrototypeLayout.stationWidth(for: geometry.size.width) + PrototypeLayout.columnGap,
                        initialTimelineOffset: timelineOffset,
                        timelineJump: timelineJump,
                        timelineDidScroll: { timeline.scrolled(to: $0, animated: $1) },
                        glassRow: { row in
                            glassRowInput(row, width: geometry.size.width, gatesFocus: gatesFocus,
                                          returnTarget: focusReturnTarget)
                        },
                        glassInputs: glassInputs(width: geometry.size.width, gatesFocus: gatesFocus,
                                                 returnTarget: focusReturnTarget),
                        glassFocusChanged: confirmFocus,
                        requestListFocus: { nativeListFocused = true },
                        motionChanged: { imports.guideMotion.setMoving($0, source: "list") }
                    ) { row in
                        // Touch draws every row with the UIKit glass row (`glassRow`); nothing is hosted.
                        #if os(tvOS)
                        if let entry = model.guideEntry(for: row) {
                            let content = guideRow(entry, width: geometry.size.width, returnTarget: focusReturnTarget,
                                                   scrollTo: nativeScroll.scrollTo)
                            rowPlane(entry) { content.inPlane(.stationary) }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                        #endif
                    } scrollingContent: { row in
                        #if os(tvOS)
                        if let entry = model.guideEntry(for: row) {
                            let content = guideRow(entry, width: geometry.size.width, returnTarget: focusReturnTarget,
                                                   scrollTo: nativeScroll.scrollTo)
                            content.inPlane(.programmes)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                        #endif
                    }
                    .focused($nativeListFocused)
                    // The list holds whole rows only: on the glass sheet it ends where the sheet's last row does, elsewhere
                    // after the last row that fits. Settled scrolling rests on row edges, so no row is cut under the times.
                    .frame(height: sheetPlan?.listHeight)
                    .modifier(PrototypeWholeGuideRows(
                        isActive: sheetPlan == nil,
                        pitch: rowPitch(width: geometry.size.width),
                        gap: PrototypeLayout.rowGap,
                        // A short Smart Guide ends at its last row: the sheet behind follows, with no empty space under it.
                        maxRows: Self.maxVisibleRows(count: model.guideRowIDs.count),
                        roomChanged: roomChanged))
                    .onChange(of: topRequest) { _, _ in
                        goToTop(scrollTo: nativeScroll.scrollTo, movesFocus: !railActive && topRequestMovesFocus)
                    }
                    .task(id: isPresented && isRestoringFocus ? restoreFocusRequest : -1) {
                        await restoreFocus(
                            scrollTo: nativeScroll.scrollTo, isVisible: nativeScroll.isVisible,
                            width: geometry.size.width)
                    }
                    #else
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: PrototypeLayout.rowGap) {
                                ForEach(model.guideChannels) { entry in
                                    rowPlane(entry) {
                                        guideRow(entry, width: geometry.size.width, returnTarget: focusReturnTarget) {
                                            proxy.scrollTo($0, anchor: $1)
                                        }
                                    }
                                    .id(entry.id)
                                    .onAppear { mountRow(entry.id) }
                                    .onDisappear { mountedRows.remove(entry.id) }
                                }
                            }
                            .scrollTargetLayout()
                            .padding(.top, PrototypeLayout.sectionLabelGap)
                        }
                        .scrollIndicators(.hidden)
                        // As the tvOS list's `motionChanged`: listings that arrive mid-scroll publish once the guide is still.
                        .onScrollPhaseChange { _, phase in
                            imports.guideMotion.setMoving(phase.isScrolling, source: "list")
                            #if DEBUG
                            GuideFramePacingProbe.shared.noteMotion()
                            #endif
                        }
                        .environment(\.liveTVGuideMotion, imports.guideMotion)
                        .onDisappear { imports.guideMotion.setMoving(false, source: "list") }
                        .verticalEdgeFadeMask(
                            fadeHeight: PrototypeLayout.verticalFade,
                            topStrength: verticalFade.leading,
                            // Fades into the tab bar while there's more below.
                            bottomStrength: verticalFade.trailing
                        )
                        .onScrollGeometryChange(for: PrototypeScrollFade.self) { geometry in
                            PrototypeScrollFade(
                                before: geometry.contentOffset.y + geometry.contentInsets.top,
                                after: geometry.contentSize.height
                                    - (geometry.contentOffset.y + geometry.containerSize.height)
                            )
                        } action: { _, fade in
                            verticalFade = fade
                        }
                        .scrollPosition(id: Binding(get: { viewport.rowID }, set: { viewport.setRow($0) }), anchor: .top)
                        .onChange(of: topRequest) { _, _ in
                            goToTop { proxy.scrollTo($0, anchor: $1) }
                        }
                        .task(id: isPresented && isRestoringFocus ? restoreFocusRequest : -1) {
                            await restoreFocus(
                                scrollTo: { proxy.scrollTo($0, anchor: $1) }, width: geometry.size.width)
                        }
                    }
                    #endif
                }
            }
            .onChange(of: geometry.size.width, initial: true) { old, new in
                guideWidth = new
                timeline.pageWidth = PrototypeLayout.timelineWidth(for: new)
                timeline.pageSeconds = PrototypeLayout.viewportSeconds(for: new)
                // Keep the same programme time at the leading edge.
                let seconds = (old > 0 ? timeline.offset : timelineOffset)
                    / PrototypeLayout.timelineX(1, for: old > 0 ? old : new)
                let adjustedOffset = max(0, PrototypeLayout.timelineX(seconds.isFinite ? seconds : 0, for: new))
                guideHours = max(guideHours, PrototypeLayout.hoursCoveringTimelineOffset(adjustedOffset, for: new))
                // Two pages ahead from the start, so the first Right presses never extend the guide mid-move.
                Self.extendGuideIfNeeded(at: adjustedOffset, width: new, hours: $guideHours, pages: 2)
                setTimelineOffset(min(
                    PrototypeLayout.maximumTimelineOffset(for: new, span: guideSpan),
                    adjustedOffset
                ))
            }
        }
        .onAppear {
            let committed = $timelineOffset
            let hours = $guideHours
            let width = $guideWidth
            // Extending the guide re-renders it, so it is done once the timeline settles, two pages ahead, in the same update
            // as the committed offset; during a move only when the next page is already in view.
            timeline.settled = {
                committed.wrappedValue = $0
                Self.extendGuideIfNeeded(at: $0, width: width.wrappedValue, hours: hours, pages: 2)
            }
            timeline.moved = { Self.extendGuideIfNeeded(at: $0, width: width.wrappedValue, hours: hours, pages: 0.5) }
        }
        .onDisappear {
            timeline.stop()
        }
        .onChange(of: guideStart) { _, _ in
            guideHours = PrototypeLayout.hoursCoveringTimelineOffset(timelineOffset, for: guideWidth)
            Self.extendGuideIfNeeded(at: timelineOffset, width: guideWidth, hours: $guideHours, pages: 2)
            refocusIfProgramLeftWindow()
        }
        .onChange(of: model.guideWindowStart) { old, new in
            shiftScrolledTimeline(from: old, to: new)
        }
        .onChange(of: timelineOffset, initial: true) { _, value in
            // Now, guide time and bookmarks move the guide from outside.
            if abs(timeline.offset - value) >= 1 {
                guideHours = max(guideHours, PrototypeLayout.hoursCoveringTimelineOffset(value, for: guideWidth))
                setTimelineOffset(value)
            }
        }
        #if os(tvOS)
        // The Liquid Glass guide fills its container edge to edge (plate at its
        // leading edge, ruler at its top) and sits flat on the app background.
        .background { PrototypeGuideSurface() }
        .focusSection()
        .onChange(of: plateRequest?.wrappedValue) { _, request in
            guard let request else { return }
            plateRequest?.wrappedValue = nil
            guard isPresented, !isRestoringFocus, !railActive, !voiceOver else { return }
            let firstVisible = nativeScroll.firstVisibleRow?()
            switch request {
            case .lastFocusedItem:
                let rememberedRow = lastFocused?.rowID
                switch LiveTVMenuRowReturn.resolve(
                    last: lastFocused,
                    isAvailable: lastFocused?.isAvailable(in: model, from: guideStart, hours: guideHours) == true,
                    isRowVisible: rememberedRow.map(nativeScroll.isVisible) == true,
                    rowOnNow: rememberedRow.flatMap { row in
                        model.guideEntry(for: row).map { _ in
                            PrototypeBrowseFocus.defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
                        }
                    },
                    firstVisibleRow: firstVisible
                ) {
                case let .item(target): requestRowFocus(target)
                case let .plate(row): focusChannelPlate(row)
                case nil: break
                }
            case .firstVisibleRow:
                if let firstVisible { focusChannelPlate(firstVisible) }
            }
        }
        .onExitCommand(perform: openToolbar.map { action in
            { if !isRestoringFocus, !TVBackConsumption.wasJustConsumed() { action() } }
        })
        #else
        .padding(.leading, PrototypeLayout.guideInset)
        .padding(.top, isEmbeddedInPlayer ? 0 : PrototypeLayout.guideInset)
        .padding(.trailing, PrototypeLayout.guideTrailingInset)
        .background {
            if !isEmbeddedInPlayer { PrototypeGuideSurface() }
        }
        .clipShape(PrototypeLayout.guideShape)
        #endif
        // The initial focus; later ones apply as they are confirmed (`confirmFocus`), in the same update.
        .onAppear { applyConfirmedFocus(confirmedFocus) }
        #if os(iOS)
        .onChange(of: selection.rowID) { _, row in
            // A tapped cell is already on screen; only follow selections made
            // elsewhere (search, playback return) so the guide stays put.
            guard row != confirmedFocus?.rowID else { return }
            scrollID = row
        }
        #endif
        .onChange(of: nowRequest) { _, _ in goToNow() }
        .onChange(of: isRestoringFocus) { _, restoring in
            if !restoring { restorationFallback = nil }
            if restoring, restorationTarget == nil {
                focusRestored(restoreFocusRequest)
            }
        }
        .onChange(of: restoreFocusRequest) { _, request in
            guard isPresented, !isLoading, model.channels.isEmpty else { return }
            recoveryFocused = true
            railActive = false
            focusRestored(request)
        }
        .onChange(of: model.guideChannelsRevision) { _, _ in
            let rows = model.guideChannels
            if rows.isEmpty, isRestoringFocus {
                focusRestored(restoreFocusRequest)
            }
            if selectedRowID.flatMap({ model.guideEntry(for: $0) }) == nil {
                focusedProgram = nil
                // A channel combined into another one is followed there, on its logo if that is where focus was.
                let section = selectedRowID?.section
                let replacement = selectedID.flatMap { model.guideRow(for: $0, preferring: section) } ?? rows.first?.id
                let wasOnPlate = if case .channel = lastFocused { true } else { false }
                selectedRowID = replacement
                selectedID = replacement?.channelID
                scrollID = replacement
                lastFocused = replacement.map {
                    wasOnPlate ? .channel($0.channelID, section: $0.section)
                        : .defaultContent(in: model, row: $0, from: guideStart, hours: guideHours)
                }
                if hasFocus, !isRestoringFocus {
                    pendingFocus = lastFocused
                    setFocus(lastFocused)
                }
            }
        }
        .onChange(of: browseReturnTarget) { _, target in
            guard requiresContentFocusHandoff, let target else { return }
            pendingFocus = target
            setFocus(target)
        }
        .background {
            PrototypeGuideLoads(
                viewport: viewport,
                requests: loadRequests(
                    active: isPresented && scenePhase == .active,
                    preparationRevision: guidePreparation?.completionRevision ?? 0),
                loadSaved: loadSavedServerGuides, loadServer: loadServerGuides, loadRest: loadRemainingServerGuides,
                loadCached: loadCachedWindow, loadLibrary: loadLibraryWindow)
        }
        .onDisappear { hasFocus = false }
    }

    private func loadSavedServerGuides(_ guideRequest: PrototypeServerGuideRequest?) async {
        guard let guideRequest else { return }
        let channelIDs = guideRequest.channels.map(\.id)
        // Publish already-saved local guide rows immediately (0 ms, no network) so
        // scrolling never shows "No guide information" while waiting on debounce,
        // per-channel gap fills, or a background VOD catalogue refresh.
        var preloadStart = guideRequest.from
        while preloadStart < guideRequest.to, !Task.isCancelled {
            let preloadEnd = min(guideRequest.to, preloadStart.addingTimeInterval(Self.guideStepSeconds))
            await imports.preloadCachedServerGuides(
                channelIDs: channelIDs,
                from: preloadStart, to: preloadEnd, into: model
            )
            preloadStart = preloadEnd
        }
    }

    /// Fetches the listings of the rows in view. `begin` claims the request once the guide has paused; from then on a
    /// row change no longer cancels it (a cold guide can take minutes to download), and `isLatest` ends it after the
    /// block being fetched so the newest rows come next. Returns whether the whole request was fetched.
    private func loadServerGuides(
        _ work: PrototypeServerGuideWork.Request, begin: () -> Bool, isLatest: () -> Bool
    ) async -> Bool {
        let guideRequest = work.window
        let channelIDs = guideRequest.channels.map(\.id)
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return false }
        // Starting a fetch marks its rows loading, which re-renders them and the screens reading the source status:
        // wait for the guide to pause, so stepping through rows (each step can change the request) costs no frame.
        await imports.guideMotion.waitUntilStill()
        guard !Task.isCancelled, begin() else { return false }
        // Block by block, so extending the guide fetches only the new hours
        // instead of re-requesting the whole span as one partly loaded chunk.
        var blockStart = guideRequest.from
        let force = appliedPreparationRevision != work.preparationRevision
        while blockStart < guideRequest.to, !Task.isCancelled {
            let blockEnd = min(guideRequest.to, blockStart.addingTimeInterval(Self.guideStepSeconds))
            await imports.reloadServerGuides(
                channelIDs: channelIDs,
                from: blockStart, to: blockEnd, into: model, force: force
            )
            blockStart = blockEnd
            if !isLatest() { break }
        }
        guard !Task.isCancelled, blockStart >= guideRequest.to else { return false }
        appliedPreparationRevision = work.preparationRevision
        return true
    }

    /// The rest of the guide once the rows in view are in, nearest rows first, so rows are filled before they are
    /// scrolled to rather than as they arrive. Loaded listings are skipped, so a move that restarts this picks up
    /// where it stopped.
    private func loadRemainingServerGuides(_ guideRequest: PrototypeServerGuideRequest?) async {
        guard let guideRequest else { return }
        let channelIDs = guideRequest.channels.map(\.id)
        let rest = PrototypeServerGuideRequest.remainingChannelIDs(
            rows: model.guideRowIDs, requested: channelIDs,
            references: imports.serverChannelReferences, enabledSourceIDs: serverGuideSourceIDs,
            feeds: model.listingChannelIDs)
        for offset in stride(from: 0, to: rest.count, by: PrototypeServerGuideRequest.prefetchBatchSize) {
            let batch = Array(rest[offset..<min(rest.count, offset + PrototypeServerGuideRequest.prefetchBatchSize)])
            var start = guideRequest.from
            while start < guideRequest.to {
                await imports.guideMotion.waitUntilStill()
                guard !Task.isCancelled else { return }
                let end = min(guideRequest.to, start.addingTimeInterval(Self.guideStepSeconds))
                await imports.reloadServerGuides(channelIDs: batch, from: start, to: end, into: model)
                start = end
            }
        }
    }

    private func loadCachedWindow(_ cachedWindowRequest: PrototypeGuideWindowRequest?) async {
        guard let cachedWindowRequest else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
        } catch is CancellationError {
            return
        } catch {
            assertionFailure("Unexpected guide window delay failure")
            return
        }
        guard !Task.isCancelled else { return }
        await imports.loadGuideWindow(
            channelIDs: cachedWindowRequest.channelIDs,
            range: cachedWindowRequest.range, into: model
        )
    }

    private func loadLibraryWindow(_ generatedWindowRequest: PrototypeLibraryGuideRequest?) async {
        guard let generatedWindowRequest else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
        } catch is CancellationError {
            return
        } catch {
            assertionFailure("Unexpected library guide delay failure")
            return
        }
        guard !Task.isCancelled else { return }
        loadLibraryGuide?(generatedWindowRequest.channelIDs, generatedWindowRequest.range)
    }

    /// The tvOS glass guide draws no section labels.
    private static var showsSectionLabels: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    private struct PrototypeGuideRowRevision: Equatable {
        let entry: LiveTVGuideChannel
        let showsSection: Bool
        let programs: [LiveTVPrototypeProgram]
        let start: Date
        let hours: Int
        let now: Date
        let width: CGFloat
        let gatesFocus: Bool
        let returnTarget: PrototypeBrowseFocus?
        let favorite: Bool
        let playing: Bool
        let gapState: LiveTVGuideGapState
        let selectionAction: LocalizedStringResource?
        let selectionMarked: Bool
        let canHide: Bool
        let routesGlassPresentation: Bool
        /// The row's programmes that have a reminder (their cells draw a bell).
        let reminders: Set<String>
        /// The row's programmes the open search names (their cells are marked).
        let searchMatches: Set<String>
        let page: Int
    }

    #if os(tvOS) || os(iOS)
    private func focusCurrentRow(_ row: LiveTVGuideRowID) {
        requestRowFocus(.defaultContent(in: model, row: row, from: guideStart, hours: guideHours),
                        usesNativeCell: true)
    }

    private func focusNowOnRow(_ row: LiveTVGuideRowID) {
        guard model.now >= guideStart, model.now < guideStart.addingTimeInterval(guideSpan) else {
            goToNow()
            return
        }
        revealCurrentTime(width: guideWidth)
        browsesTimeline = false
        requestRowFocus(horizontalNowTarget(on: row))
    }

    /// Where `focusNowOnRow` lands when all it does is focus the programme on now: nil while the timeline is being
    /// browsed (it ends that) or when now is outside the guide (it goes to now).
    private func nowTimelineX() -> CGFloat? {
        guard !browsesTimeline, model.now >= guideStart, model.now < guideStart.addingTimeInterval(guideSpan) else {
            return nil
        }
        return PrototypeLayout.timelineX(model.now.timeIntervalSince(guideStart), for: guideWidth)
    }

    private func isAtNowBoundary(_ row: LiveTVGuideRowID, offset: CGFloat, focus: PrototypeBrowseFocus?) -> Bool {
        let nowX = PrototypeLayout.timelineX(model.now.timeIntervalSince(guideStart), for: guideWidth)
        return model.now >= guideStart && model.now < guideStart.addingTimeInterval(guideSpan)
            && offset <= nowX + 1 && (focus ?? confirmedFocus) == horizontalNowTarget(on: row)
    }

    private func focusChannelPlate(_ row: LiveTVGuideRowID) {
        browsesTimeline = false
        requestRowFocus(.channel(row.channelID, section: row.section))
    }

    private func horizontalSlots(on row: LiveTVGuideRowID) -> [LiveTVGuideSlot] {
        let programs = model.programs(for: row.channelID, from: guideStart, hours: guideHours)
        guard !programs.isEmpty else { return [] }
        return PrototypeGuideRow.drawnSlots(programs: programs, start: guideStart, span: guideSpan, width: guideWidth)
    }

    private func horizontalTarget(for slot: LiveTVGuideSlot, on row: LiveTVGuideRowID) -> PrototypeBrowseFocus {
        if let program = slot.program {
            return .program(channelID: row.channelID, programID: program.id, section: row.section)
        }
        return .channelContent(row.channelID, slotID: slot.id, section: row.section)
    }

    private func horizontalNowTarget(on row: LiveTVGuideRowID) -> PrototypeBrowseFocus {
        if let slot = horizontalSlots(on: row).first(where: { $0.start <= model.now && model.now < $0.end }) {
            return horizontalTarget(for: slot, on: row)
        }
        return .channelContent(row.channelID, section: row.section)
    }

    /// UIKit can ignore a clipped preceding cell even when a few points of it are visible.
    /// Reveal and focus that cell together, without using the press on the pinned column.
    private func focusEarlierSlot(
        _ row: LiveTVGuideRowID, offset: CGFloat, viewport: CGFloat, focus: PrototypeBrowseFocus?
    ) -> Bool {
        let current = focus ?? confirmedFocus
        let slots = horizontalSlots(on: row)
        guard let index = slots.firstIndex(where: { horizontalTarget(for: $0, on: row) == current }),
              index > slots.startIndex else { return false }
        let previous = slots[index - 1]
        let start = PrototypeLayout.timelineX(previous.start.timeIntervalSince(guideStart), for: guideWidth)
        let end = PrototypeLayout.timelineX(previous.end.timeIntervalSince(guideStart), for: guideWidth)
        let reveal = max(0, min(offset, max(start, end - viewport)))
        guard offset - reveal <= viewport else { return false }
        if reveal < offset {
            // The earlier programme is revealed on the same ~100 ms shift as a Right move (not under Reduce Motion).
            setTimelineOffset(reveal, animated: !reduceMotion)
            nativeScroll.jump(toTimelineOffset: reveal, animated: !reduceMotion)
        }
        requestRowFocus(horizontalTarget(for: previous, on: row))
        return true
    }

    private func requestRowFocus(_ target: PrototypeBrowseFocus, usesNativeCell: Bool = false) {
        let row = target.rowID
        pendingFocus = target
        if !isRestoringFocus {
            // The glass list scrolls the row in and retries until the control is drawn.
            #if DEBUG
            GuideNavigationProfileHook.verticalRoute?("submit row=\(row.channelID) glass=true")
            #endif
            nativeScroll.focus(target)
            pendingFocus = nil
            return
        }
        let ready = usesNativeCell ? nativeScroll.hasVisibleCell(row) : mountedRows.contains(row)
        #if DEBUG
        GuideNavigationProfileHook.verticalRoute?("request row=\(row.channelID) nativeReady=\(ready) mounted=\(mountedRows.contains(row)) visible=\(nativeScroll.isVisible(row)) restoring=\(isRestoringFocus)")
        #endif
        if ready {
            completePendingFocus(row)
        } else {
            nativeScroll.scrollTo(row, anchor: .center)
            if usesNativeCell, pendingFocus == target, nativeScroll.hasVisibleCell(row, layingOut: true) {
                completePendingFocus(row)
            }
        }
    }
    #endif

    /// A row's stationary content: the touch guide's section label, then the row. It reports mounting for focus restoration.
    private func rowPlane<Content: View>(
        _ entry: LiveTVGuideChannel, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.sectionLabelGap) {
            #if !os(tvOS)
            if entry.startsSection, entry.section != model.guideChannels.first?.section {
                PrototypeGuideSectionLabel(section: entry.section)
            }
            #endif
            content()
        }
        .id(entry.id)
        .onAppear { mountRow(entry.id) }
        .onDisappear { mountedRows.remove(entry.id) }
    }

    private func mountRow(_ row: LiveTVGuideRowID) {
        mountedRows.insert(row)
        completePendingFocus(row)
    }

    private func guideRow(
        _ entry: LiveTVGuideChannel, width: CGFloat, returnTarget: PrototypeBrowseFocus?,
        scrollTo: @escaping (LiveTVGuideRowID, UnitPoint) -> Void
    ) -> PrototypeGuideRow {
        let channel = entry.channel
        return PrototypeGuideRow(
            channel: channel, section: entry.section,
            programs: model.programs(for: channel.id, from: guideStart, hours: guideHours),
            start: guideStart, now: model.now,
            width: width, span: guideSpan, timeline: timeline, focus: $focused,
            railActive: (railActive && restrictDirectionalEntry)
                || isRestoringFocus || requiresContentFocusHandoff,
            returnTarget: returnTarget,
            favorite: model.favoriteIDs.contains(channel.id),
            playing: model.playingChannelID == channel.id,
            toggleFavorite: { model.toggleFavoriteWithFeedback(channel.id) },
            tune: { tune(entry.id) }, details: details, controls: openControls,
            top: { goToTop(scrollTo: scrollTo) }, goToNow: goToNow,
            focusChanged: confirmFocus, sources: openSources, guideTime: openGuideTime,
            hide: hideChannel.map { action in { action(channel, entry.id) } },
            guideGapState: imports.gapState(for: channel, from: dataRange.start, to: dataRange.end),
            selectionAction: selectionAction.map {
                selectedChannelIDs.contains(channel.id) ? "Show in Multiview" : $0
            },
            selectionMarked: selectedChannelIDs.contains(channel.id),
            openLibraryItem: openLibraryItem,
            selectedTarget: touchSelection,
            selectForPreview: previewChannel.map { action in { action(entry.id) } },
            onChannelSelect: onChannelSelect.map { action in { action(channel) } },
            onProgramHold: onProgramHold.map { action in { program, frame in action(channel, program, frame) } },
            onProgramRemind: onProgramRemind.map { action in { program in action(channel, program) } },
            reminderProgramIDs: onProgramRemind == nil ? [] : model.reminders.programIDs(on: channel.id),
            searchMatchIDs: model.searchGuideProgramIDs(on: channel.id)
        )
    }

    /// Enabled server sources whose guide can be read.
    private var serverGuideSourceIDs: Set<String> {
        Set(imports.serverSourceSummaries.filter {
            $0.value.isEnabled && $0.value.availability?.supportsGuide == true
                && $0.value.guideFailure != .permissionDenied
        }.map(\.key))
    }

    private func serverGuideRequest(top: LiveTVGuideRowID?, active: Bool) -> PrototypeServerGuideRequest? {
        // The remounted viewport already has its listings. Resume window requests on full publication.
        guard active, !imports.isPresentingRetainedRows else { return nil }
        let guideSources = serverGuideSourceIDs
        guard !guideSources.isEmpty else { return nil }
        return PrototypeServerGuideRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex(near: top),
            references: imports.serverChannelReferences, enabledSourceIDs: guideSources,
            from: dataRange.start, to: dataRange.end,
            catalogRefreshes: Dictionary(uniqueKeysWithValues: imports.serverSources.compactMap { source in
                source.lastRefresh.map { (source.id, $0) }
            }),
            feeds: model.listingChannelIDs
        )
    }

    private var guideStart: Date {
        timeAnchor.addingTimeInterval(guideOffset)
    }

    private var scrollID: LiveTVGuideRowID? {
        get {
            #if os(tvOS)
            viewport.untracked
            #else
            viewport.rowID
            #endif
        }
        nonmutating set { viewport.setRow(newValue) }
    }

    private func guideAnchorIndex(near top: LiveTVGuideRowID?) -> Int? {
        model.guideRowIndex(near: top ?? confirmedFocus?.rowID ?? selectedRowID)
    }

    private func cachedGuideRequest(top: LiveTVGuideRowID?, active: Bool) -> PrototypeGuideWindowRequest? {
        guard active, imports.supportsDurableCatalog else { return nil }
        return PrototypeGuideWindowRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex(near: top),
            from: dataRange.start, to: dataRange.end,
            sources: imports.guideSources, enabledSourceIDs: imports.enabledSourceIDs,
            mappings: imports.mappingOverrides, feeds: model.listingChannelIDs
        )
    }

    private func libraryGuideRequest(top: LiveTVGuideRowID?, active: Bool) -> PrototypeLibraryGuideRequest? {
        guard active, let libraryCatalog, !libraryCatalog.channels.isEmpty else { return nil }
        return PrototypeLibraryGuideRequest(
            catalog: libraryCatalog, rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex(near: top),
            from: dataRange.start, to: dataRange.end
        )
    }

    /// Listings are loaded for the six-hour block being viewed and the blocks
    /// either side, not the whole browsable span, so a long guide keeps a
    /// bounded amount of data live and each move loads only what it reaches.
    private var dataRange: DateInterval {
        let step = Self.guideStepSeconds
        let end = guideStart.addingTimeInterval(guideSpan)
        let first = guideStart.addingTimeInterval(Double(max(0, timeline.block - 1)) * step)
        let last = min(end, guideStart.addingTimeInterval(Double(timeline.block + 2) * step))
        return DateInterval(start: min(first, last), end: last)
    }

    private var allChannelsHidden: Bool {
        guard model.visibleChannels.isEmpty else { return false }
        let hidden = model.effectiveHiddenChannelIDs
        return !model.channels.isEmpty && model.channels.allSatisfy { hidden.contains($0.id) }
    }

    private var currentSection: LiveTVGuideSection {
        scrollID.flatMap { model.guideEntry(for: $0)?.section }
            ?? model.guideChannels.first?.section ?? .channels
    }

    private var returnTarget: PrototypeBrowseFocus? {
        if isRestoringFocus { return restorationFallback ?? restorationTarget }
        return browseReturnTarget
    }

    private var browseReturnTarget: PrototypeBrowseFocus? {
        if let lastFocused, lastFocused.rowID == selectedRowID,
           lastFocused.isAvailable(in: model, from: guideStart, hours: guideHours) {
            return lastFocused
        }
        let row = selectedID.flatMap {
            model.guideRow(for: $0, preferring: selectedRowID?.section)
        } ?? model.guideChannels.first?.id
        return row.map { .defaultContent(in: model, row: $0, from: guideStart, hours: guideHours) }
    }

    /// `LiveTVContentFocusHandoff`: only while the guide holds focus (a confirmed cell, also one that just left the guide).
    private var requiresContentFocusHandoff: Bool {
        guard let lastFocused else { return false }
        return LiveTVContentFocusHandoff.isRequired(
            guideHoldsFocus: confirmedFocus != nil, isPresented: isPresented, railActive: railActive,
            isRestoringFocus: isRestoringFocus, rememberedIsOnSelectedRow: lastFocused.rowID == selectedRowID,
            rememberedIsAvailable: lastFocused.isAvailable(in: model, from: guideStart, hours: guideHours))
    }

    private var restorationTarget: PrototypeBrowseFocus? {
        restoresPlaybackFocus ? playbackReturnTarget : browseReturnTarget
    }

    private var playbackReturnTarget: PrototypeBrowseFocus? {
        .returningToPlayback(
            in: model, selectedChannelID: selectedID, originRow: watchOrigin,
            from: guideStart, hours: guideHours
        )
    }

    private func completePendingFocus(_ id: LiveTVGuideRowID) {
        guard !isRestoringFocus, pendingFocus?.rowID == id else { return }
        #if DEBUG && os(tvOS)
        GuideNavigationProfileHook.verticalRoute?("submit row=\(id.channelID) repeated=\(focused == pendingFocus) alreadyConfirmed=\(confirmedFocus == pendingFocus) visible=\(nativeScroll.isVisible(id))")
        #endif
        setFocus(pendingFocus)
        pendingFocus = nil
    }

    /// On touch, the last thing tapped is the selection the info bar shows.
    private var touchSelection: PrototypeBrowseFocus? {
        #if os(iOS)
        confirmedFocus
        #else
        nil
        #endif
    }

    /// Moves focus to `target`: through the native list on tvOS, whose rows are UIKit.
    private func setFocus(_ target: PrototypeBrowseFocus?) {
        #if os(tvOS)
        if let target { nativeScroll.focus(target) }
        #else
        focused = target
        #endif
    }

    #if os(tvOS) || os(iOS)
    /// Everything `glassRowInput` reads that isn't observable model data, so the list reuses a row's input until one changes.
    private struct GlassInputs: Hashable {
        let start: Date
        let hours: Int
        let width: CGFloat
        let rowHeight: CGFloat
        let fontSize: CGFloat
        let titleLines: Int
        let dataRange: DateInterval
        let gatesFocus: Bool
        let returnTarget: PrototypeBrowseFocus?
        /// Touch: the tapped control, drawn with the focused look.
        let touchSelection: PrototypeBrowseFocus?
        let selectionAction: String?
        let selected: Set<String>
        let offersReminders: Bool
        let isLight: Bool
        let isRightToLeft: Bool
        let locale: Locale
        let timeZone: TimeZone
        let calendar: Calendar
        let isEnabled: Bool
        let animatesBars: Bool
        /// Which optional actions exist (their closures aren't compared).
        let actions: [Bool]
    }

    private func glassInputs(width: CGFloat, gatesFocus: Bool, returnTarget: PrototypeBrowseFocus?) -> AnyHashable {
        AnyHashable(GlassInputs(
            start: guideStart, hours: guideHours, width: width, rowHeight: guideRowHeight(width: width), fontSize: glassFontSize,
            titleLines: guideDensity.titleLines, dataRange: dataRange, gatesFocus: gatesFocus, returnTarget: gatesFocus ? returnTarget : nil,
            touchSelection: touchSelection,
            // The native collection cache needs a Hashable signature; UIKit resolves the actual row label.
            selectionAction: selectionAction.map { LiveTVDisplayText.resolve($0, locale: locale) }, selected: selectedChannelIDs,
            offersReminders: onProgramRemind != nil, isLight: palette.isLight,
            isRightToLeft: layoutDirection == .rightToLeft, locale: locale, timeZone: timeZone, calendar: calendar,
            isEnabled: isEnabled, animatesBars: !reduceMotion && !animationsPaused,
            actions: [hideChannel != nil, renameChannel != nil, changeLogo != nil, previewChannel != nil, onChannelSelect != nil,
                      onProgramHold != nil, openLibraryItem != nil]))
    }

    /// The most rows the list holds. tvOS: `guideVisibleRows`. Touch: as many as fit, the screen's height being the limit.
    private static func maxVisibleRows(count: Int) -> Int {
        #if os(tvOS)
        max(1, min(PrototypeLayout.guideVisibleRows, count))
        #else
        max(1, count)
        #endif
    }

    /// What a native list row draws, compared to decide whether its hosted content is rebuilt.
    private func nativeRowRevision(
        _ row: LiveTVGuideRowID, width: CGFloat, gatesFocus: Bool, returnTarget focusReturnTarget: PrototypeBrowseFocus?
    ) -> PrototypeGuideRowRevision? {
        model.guideEntry(for: row).map { entry in
            PrototypeGuideRowRevision(
                entry: entry,
                showsSection: Self.showsSectionLabels
                    && entry.startsSection && entry.section != model.guideChannels.first?.section,
                programs: model.programs(for: row.channelID, from: guideStart, hours: guideHours),
                start: guideStart, hours: guideHours, now: model.now,
                width: width, gatesFocus: gatesFocus,
                returnTarget: gatesFocus && focusReturnTarget?.rowID == row ? focusReturnTarget : nil,
                favorite: model.favoriteIDs.contains(row.channelID),
                playing: model.playingChannelID == row.channelID,
                gapState: imports.gapState(
                    for: entry.channel, from: dataRange.start, to: dataRange.end),
                selectionAction: selectionAction,
                selectionMarked: selectedChannelIDs.contains(row.channelID),
                canHide: hideChannel != nil,
                routesGlassPresentation: onChannelSelect != nil || onProgramHold != nil,
                reminders: onProgramRemind == nil ? [] : model.reminders.programIDs(on: row.channelID),
                searchMatches: model.searchGuideProgramIDs(on: row.channelID),
                page: timeline.page)
        }
    }

    /// One glass row's drawing and actions (the UIKit counterpart of `guideRow`).
    private func glassRowInput(
        _ row: LiveTVGuideRowID, width: CGFloat, gatesFocus: Bool, returnTarget: PrototypeBrowseFocus?
    ) -> PrototypeGuideGlassRowInput? {
        guard let entry = model.guideEntry(for: row) else { return nil }
        let channel = entry.channel
        let programs = model.programs(for: channel.id, from: guideStart, hours: guideHours)
        let slots = programs.isEmpty ? [] : PrototypeGuideRow.drawnSlots(
            programs: programs, start: guideStart, span: guideSpan, width: width)
        let marked = selectedChannelIDs.contains(channel.id)
        var rowModel = PrototypeGuideGlassRowModel(
            row: row, channel: channel, programs: programs, slots: slots,
            start: guideStart, span: guideSpan, now: model.now, width: width,
            rowHeight: guideRowHeight(width: width),
            fontSize: glassFontSize,
            favorite: model.favoriteIDs.contains(channel.id),
            playing: model.playingChannelID == channel.id,
            gapState: imports.gapState(for: channel, from: dataRange.start, to: dataRange.end),
            selectionAction: selectionAction.map { marked ? "Show in Multiview" : $0 },
            selectionMarked: marked,
            offersReminders: onProgramRemind != nil,
            reminders: onProgramRemind == nil ? [] : model.reminders.programIDs(on: channel.id),
            searchMatches: model.searchGuideProgramIDs(on: channel.id),
            dimsUnmatched: model.searchGuide?.isComplete == true,
            channelMatches: model.searchGuideChannelMatches(channel.id),
            gatesFocus: gatesFocus,
            returnTarget: gatesFocus && returnTarget?.rowID == row ? returnTarget : nil,
            plate: PrototypeGuideGlassPlateModel(
                mark: stationMarks.read(channel), qualityBadge: channel.guideQualityBadgeText(),
                isLightTheme: palette.isLight),
            animatesBars: !reduceMotion && !animationsPaused,
            isRightToLeft: layoutDirection == .rightToLeft,
            isEnabled: isEnabled, locale: locale, timeZone: timeZone, calendar: calendar,
            titleLines: guideDensity.titleLines)
        if let selection = touchSelection, selection.rowID == row { rowModel.touchSelection = selection }
        #if os(iOS)
        let unfilled = PrototypeLayout.rowHeight(for: width, scaledHeight: nativeRowHeight)
        if unfilled < rowModel.rowHeight { rowModel.plateContentHeight = unfilled }
        rowModel.pureBlackTheme = palette.isPureBlack
        #endif
        var actions = PrototypeGuideGlassRowActions()
        actions.tune = { tune(row) }
        actions.details = details
        actions.controls = openControls
        actions.top = { goToTop(scrollTo: nativeScroll.scrollTo) }
        actions.goToNow = goToNow
        actions.sources = openSources
        actions.guideTime = openGuideTime
        actions.toggleFavorite = { model.toggleFavoriteWithFeedback(channel.id) }
        actions.hide = hideChannel.map { action in { action(channel, row) } }
        if let renameChannel, channel.source == .iptv { actions.renameChannel = { renameChannel(channel) } }
        if let changeLogo, model.canChangeLogo(of: channel) { actions.changeLogo = { changeLogo(channel) } }
        actions.openLibraryItem = openLibraryItem
        actions.selectForPreview = previewChannel.map { action in { action(row) } }
        actions.onChannelSelect = onChannelSelect.map { action in { action(channel) } }
        actions.onProgramHold = onProgramHold.map { action in { program, frame in action(channel, program, frame) } }
        actions.onProgramRemind = onProgramRemind.map { action in { program in action(channel, program) } }
        actions.logoModel = model
        return PrototypeGuideGlassRowInput(model: rowModel, actions: actions)
    }
    #endif

    private func confirmFocus(_ target: PrototypeBrowseFocus, _ isFocused: Bool) {
        #if DEBUG && os(tvOS)
        if isFocused { GuideNavigationProfileHook.focus?(target) }
        #endif
        model.noteGuideInteraction()
        let previous = focusMemory.confirmedFocus
        let next = isFocused ? target : (previous == target ? nil : previous)
        guard next != previous else { return }
        #if os(tvOS)
        // From one cell to another: only bookkeeping changes, so it is recorded without re-running the body.
        if previous != nil, let next {
            focusMemory.confirmedFocus = next
            applyConfirmedFocus(next, quietly: true)
            return
        }
        #endif
        confirmedFocus = next
        applyConfirmedFocus(next)
    }

    /// What a confirmed focus changes: the selection, the remembered cell, the rail. Applied with the focus itself, so a
    /// move re-renders the guide once rather than once for the focus and again for what follows from it.
    private func applyConfirmedFocus(_ target: PrototypeBrowseFocus?, quietly: Bool = false) {
        if hasFocus != (target != nil) { hasFocus = target != nil }
        if let target {
            if pendingFocus == target { pendingFocus = nil }
            switch target {
            case .channel, .channelContent:
                focusedProgram = nil
            case .program(let channelID, let programID, _):
                focusedProgram = model.programs(for: channelID, from: guideStart, hours: guideHours)
                    .first { $0.id == programID }
            }
            selectedID = target.channelID
            selectedRowID = target.rowID
            if !isEmbeddedInPlayer { imports.noteGuideFocus(target.channelID) }
            if quietly { focusMemory.lastFocused = target } else { lastFocused = target }
            if !restrictDirectionalEntry { restrictDirectionalEntry = true }
            if railActive { railActive = false }
            if isRestoringFocus, target == returnTarget {
                focusRestored(restoreFocusRequest)
            }
        }
    }

    /// `isVisible` lets a row that is already on screen keep its position: focus is restored on it without a scroll.
    private func restoreFocus(
        scrollTo: (LiveTVGuideRowID, UnitPoint) -> Void,
        isVisible: (LiveTVGuideRowID) -> Bool = { _ in false },
        width: CGFloat
    ) async {
        guard isPresented, isRestoringFocus else { return }
        let request = restoreFocusRequest
        if restoresPlaybackFocus { revealCurrentTime(width: width) }
        guard let target = restorationTarget else {
            railActive = false
            focusRestored(request)
            return
        }
        pendingFocus = nil
        restorationFallback = nil
        let mayScroll = guideFocusMayScroll
        let needsScroll = mayScroll && !isVisible(target.rowID)
        if needsScroll { scrollTo(target.rowID, .center) }
        if needsScroll && !reduceMotion { try? await Task.sleep(for: .milliseconds(340)) }
        else { await Task.yield() }
        guard !Task.isCancelled else { return }
        guard var latestTarget = restorationTarget else {
            railActive = false
            focusRestored(request)
            return
        }
        if restoresPlaybackFocus { revealCurrentTime(width: width) }
        if mayScroll, latestTarget.rowID != target.rowID, !isVisible(latestTarget.rowID) {
            scrollTo(latestTarget.rowID, .center)
        }
        #if os(tvOS)
        if !mayScroll, !isVisible(latestTarget.rowID) {
            // A saved focus row can still be admitted without being in the saved viewport.
            // Keep the viewport and hand off to the first mounted row instead.
            if scrollID == nil { await waitForRow(latestTarget.rowID) }
            guard !Task.isCancelled else { return }
            if !isVisible(latestTarget.rowID), let row = scrollID, isVisible(row) {
                latestTarget = .defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
                restorationFallback = latestTarget
            }
        }
        #endif
        await waitForRow(latestTarget.rowID)
        guard !Task.isCancelled else { return }
        setFocus(latestTarget)
        await waitForFocus(latestTarget)
        guard !Task.isCancelled else { return }
        if confirmedFocus == latestTarget {
            focusRestored(request)
            return
        }
        let fallback = PrototypeBrowseFocus.channel(latestTarget.channelID, section: latestTarget.rowID.section)
        restorationFallback = fallback
        if mayScroll, !isVisible(latestTarget.rowID) { scrollTo(latestTarget.rowID, .center) }
        await Task.yield()
        guard !Task.isCancelled else { return }
        HandoffDiagnostics.emit("LIVE_TV event=guideFocusFallback kind=channel")
        setFocus(fallback)
        await waitForFocus(fallback)
        guard !Task.isCancelled else { return }
        if confirmedFocus != fallback {
            HandoffDiagnostics.emit("LIVE_TV event=guideFocusRestore result=unconfirmed")
            // A failed handoff must not strand directional focus on the sidebar.
            restrictDirectionalEntry = false
        }
        railActive = false
        focusRestored(request)
    }

    private func waitForRow(_ row: LiveTVGuideRowID) async {
        for _ in 0..<10 {
            #if os(tvOS)
            guard !Task.isCancelled, !nativeScroll.hasVisibleCell(row, layingOut: true) else { return }
            #else
            guard !Task.isCancelled, !mountedRows.contains(row) else { return }
            #endif
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func waitForFocus(_ target: PrototypeBrowseFocus) async {
        for _ in 0..<8 {
            guard !Task.isCancelled, confirmedFocus != target else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The window start moved while the viewer has scrolled right: the anchor follows the clock and
    /// the scroll gives back the same distance, so the programmes on screen stay where they are.
    /// A guide at its start is moved by the owner, and a guide set to another day stays put.
    private func shiftScrolledTimeline(from old: Date, to new: Date) {
        guard guideOffset == 0, timelineOffset > 0, timeAnchor == old, new > old, guideWidth > 0 else { return }
        let shifted = LiveTVGuideClock.timelineAfterShift(
            anchor: old, offset: timelineOffset, newAnchor: new,
            pointsPerSecond: PrototypeLayout.timelineX(1, for: guideWidth))
        let apply = {
            timeAnchor = shifted.anchor
            setTimelineOffset(shifted.offset)
        }
        if reduceMotion || new.timeIntervalSince(old) > LiveTVGuideClock.slot { apply() }
        else { withAnimation(.easeInOut(duration: LiveTVGuideClock.shiftAnimationDuration), apply) }
    }

    /// The window moved on with the clock: a focused programme that ended before the new start has
    /// scrolled out, so focus moves to the same channel's current programme. The row never changes.
    private func refocusIfProgramLeftWindow() {
        guard guideStart == model.guideWindowStart,
              case .program(let channelID, let programID, let section)? = confirmedFocus,
              let focusedProgram, focusedProgram.id == programID, focusedProgram.end <= guideStart,
              let row = confirmedFocus?.rowID else { return }
        let target: PrototypeBrowseFocus = model.programToFocusAfterWindowShift(
            focusedProgramID: programID, channelID: channelID
        ).map { .program(channelID: channelID, programID: $0.id, section: section) }
            ?? .defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
        lastFocused = target
        pendingFocus = target
        setFocus(target)
    }

    private func revealCurrentTime(width: CGFloat) {
        if model.now < guideStart || model.now >= guideStart.addingTimeInterval(Double(guideHours) * 3_600) {
            goToNow()
        }
        let viewport = PrototypeLayout.viewportSeconds(for: width)
        let visibleStart = guideStart.addingTimeInterval(
            Double(timeline.offset / PrototypeLayout.timelineX(1, for: width))
        )
        let visibleEnd = visibleStart.addingTimeInterval(viewport)
        if model.now < visibleStart || model.now >= visibleEnd {
            setTimelineOffset(min(PrototypeLayout.maximumTimelineOffset(for: width, span: guideSpan), max(
                0, PrototypeLayout.timelineX(model.now.timeIntervalSince(guideStart) - viewport / 4, for: width)
            )))
        }
    }

    private static let initialGuideHours = Int(PrototypeLayout.timelineSpanSeconds / 3_600)
    private static let guideStepSeconds = PrototypeLayout.timelineSpanSeconds

    private var guideSpan: TimeInterval { TimeInterval(guideHours) * 3_600 }

    /// Adds the next six hours once the viewer is within a screen of the end,
    /// so listings are requested before they are reached.
    private static func extendGuideIfNeeded(at offset: CGFloat, width: CGFloat, hours: Binding<Int>, pages: CGFloat) {
        let span = TimeInterval(hours.wrappedValue) * 3_600
        guard width > 0, span < PrototypeLayout.maximumTimelineSpanSeconds else { return }
        let remaining = PrototypeLayout.maximumTimelineOffset(for: width, span: span) - offset
        guard remaining <= PrototypeLayout.timelineWidth(for: width) * pages else { return }
        hours.wrappedValue = min(
            Int(PrototypeLayout.maximumTimelineSpanSeconds / 3_600),
            hours.wrappedValue + Int(Self.guideStepSeconds / 3_600))
    }

    /// Moves the rows and the owner's committed offset together, so a pending
    /// scroll commit can't restore where the guide was.
    private func setTimelineOffset(_ offset: CGFloat, animated: Bool = false) {
        timeline.reset(to: offset, animated: animated)
        timelineOffset = offset
        #if os(tvOS)
        timelineJump = PrototypeGuideTimelineJump(offset: offset, sequence: (timelineJump?.sequence ?? 0) + 1)
        #endif
    }

    private func goToNow() {
        #if os(tvOS)
        browsesTimeline = false
        #endif
        model.alignGuideWindowToNow()
        timeAnchor = model.guideWindowStart
        guideOffset = 0
        guideHours = Self.initialGuideHours
        setTimelineOffset(0)
        if let row = selectedRowID, model.guideEntry(for: row) != nil {
            let target = PrototypeBrowseFocus.defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
            lastFocused = target
            pendingFocus = target
            setFocus(target)
        }
    }

    private func goToTop(scrollTo: (LiveTVGuideRowID, UnitPoint) -> Void, movesFocus: Bool = true) {
        guard let first = model.guideChannels.first else { return }
        selectedID = first.channel.id
        selectedRowID = first.id
        focusedProgram = nil
        scrollTo(first.id, .top)
        if movesFocus {
            railActive = false
            pendingFocus = .defaultContent(in: model, row: first.id, from: guideStart, hours: guideHours)
            setFocus(pendingFocus)
        } else {
            // Down from the heading then lands on the first row's current programme, not the cell of the old list.
            lastFocused = .defaultContent(in: model, row: first.id, from: guideStart, hours: guideHours)
        }
    }
}

struct PrototypeGuideSectionLabel: View {
    let section: LiveTVGuideSection
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .caption) private var fontSize = PrototypeLayout.sectionFontSize

    var body: some View {
        Text(section.title)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(palette.secondaryText)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, PrototypeLayout.rowInset)
            #if os(tvOS)
            .frame(height: PrototypeLayout.guideSectionLabelHeight(fontSize: fontSize), alignment: .leading)
            #else
            .frame(minHeight: PrototypeLayout.sectionLabelHeight, alignment: .leading)
            #endif
            .accessibilityAddTraits(.isHeader)
    }
}

struct PrototypeTimeRuler: View {
    let start: Date
    let now: Date
    let width: CGFloat
    let timelineOffset: CGFloat
    /// The offset the time labels are built around: the committed (resting) one, so a page move only slides the labels
    /// already built instead of formatting new ones in the press's frame. `nil` builds around `timelineOffset`.
    var tickAnchor: CGFloat?
    var shiftAnimation: Animation?
    let section: LiveTVGuideSection
    let showsNowMarker: Bool
    var isLoading = false
    var span: TimeInterval = PrototypeLayout.timelineSpanSeconds
    @Environment(\.themePalette) private var palette
    @Environment(\.calendar) private var calendar
    #if os(tvOS)
    @Environment(\.prototypeGuideSheetPlan) private var sheetPlan
    #endif
    @Environment(\.layoutDirection) private var direction
    @ScaledMetric(relativeTo: .caption) private var scaledHeight: CGFloat = PrototypeLayout.rulerHeight
    #if os(iOS)
    @Environment(\.liveTVGuideHeadingTitle) private var headingTitle
    @ScaledMetric(relativeTo: .caption) private var headingFontSize = PrototypeLayout.sectionFontSize
    #endif

    /// The sheet's shorter ruler while the guide sits on it.
    private var height: CGFloat {
        #if os(tvOS)
        sheetPlan?.rulerHeight ?? scaledHeight
        #else
        scaledHeight
        #endif
    }

    var body: some View {
        HStack(alignment: .center, spacing: PrototypeLayout.columnGap) {
            Group {
                #if os(tvOS)
                // The channel heading is drawn above the guide; this cell stays empty.
                Color.clear.frame(height: height)
                #else
                if isLoading {
                    PrototypeSkeletonText(font: .caption, fraction: 0.6)
                        .padding(.horizontal, PrototypeLayout.rowInset)
                        .frame(height: height)
                } else if let headingTitle {
                    // The tvOS caption: quiet text (the hero's Smart Guide button carries the action and VoiceOver label).
                    Text(verbatim: headingTitle)
                        .font(.system(size: headingFontSize, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1).truncationMode(.tail)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, PrototypeLayout.rowInset)
                        .frame(height: height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    PrototypeGuideSectionLabel(section: section)
                }
                #endif
            }
            .frame(width: PrototypeLayout.stationWidth(for: width), alignment: .leading)
            GeometryReader { geometry in
                let tickWidth = geometry.size.width * 1_800 / PrototypeLayout.viewportSeconds(for: width)
                let ticks = visibleTicks(tickWidth: tickWidth)
                HStack(spacing: 0) {
                    // Only labels around the visible time are built; the rest is space.
                    Color.clear.frame(width: CGFloat(ticks.lowerBound) * tickWidth)
                    ForEach(ticks, id: \.self) { tick in
                        let time = start.addingTimeInterval(TimeInterval(tick * 1_800))
                        // A time the timeline has scrolled past slides in to the visible edge, and goes once it
                        // no longer fits before the next one, so no time reads cut off.
                        let lead = PrototypeGuideCellMetrics.rulerLabelLead(
                            offset: timelineOffset, tickX: CGFloat(tick) * tickWidth, tickWidth: tickWidth,
                            labelWidth: PrototypeGuideCellMetrics.rulerLabelWidth(fontSize: PrototypeLayout.rulerFontSize))
                        // Midnight carries the new day's name.
                        Text(time, format: calendar.startOfDay(for: time) == time
                            ? .dateTime.weekday(.abbreviated).hour().minute()
                            : .dateTime.hour().minute())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            #if os(tvOS)
                            .font(.system(size: PrototypeLayout.rulerFontSize, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(PrototypePlayingGlass.rulerInkOpacity))
                            .padding(.leading, PrototypeLayout.rulerLabelInset)
                            #else
                            .padding(.leading, PrototypeLayout.rowInset)
                            #endif
                            .padding(.leading, lead ?? 0)
                            .opacity(lead == nil ? 0 : 1)
                            .frame(width: tickWidth, alignment: .leading)
                    }
                }
                .frame(width: PrototypeLayout.timelineContentWidth(for: width, span: span), height: height,
                       alignment: .leading)
                .frame(width: geometry.size.width, alignment: .leading)
                .offset(x: direction == .rightToLeft ? timelineOffset : -timelineOffset)
                // The rows move on the system's ~100 ms ease-out; the times follow on the same curve, in step.
                .animation(shiftAnimation, value: timelineOffset)
            }
            .frame(height: height)
            .horizontalEdgeFadeMask(
                fadeWidth: PrototypeLayout.horizontalFade,
                leadingStrength: horizontalFade.leading,
                trailingStrength: horizontalFade.trailing
            )
            .overlay(alignment: .leading) {
                // Once browsing leaves today, the day stays pinned at the start.
                if let visibleDay, !isLoading {
                    Text(visibleDay, format: .dateTime.weekday(
                        PrototypeLayout.isCompact(width) ? .abbreviated : .wide))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, PrototypeLayout.rowInset)
                        .frame(maxHeight: .infinity)
                        .background(Capsule().fill(palette.cardOpaqueSurface))
                }
            }
            .overlay(alignment: .bottom) {
                // Apple-style tvOS shows "now" by the focused programme's fill instead.
                if showsNowMarker && Self.drawsNowMarker {
                    PrototypeNowMarker(
                        start: start, now: now, timelineOffset: timelineOffset,
                        viewportSeconds: PrototypeLayout.viewportSeconds(for: width),
                        timelineWidth: PrototypeLayout.timelineWidth(for: width)
                    )
                        .offset(y: PrototypeNowMarker.rulerOffset)
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(palette.primaryText)
    }

    private static var drawsNowMarker: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    /// Half-hour ticks from a screen before the visible time to a screen after it.
    private func visibleTicks(tickWidth: CGFloat) -> Range<Int> {
        let count = Int(span / 1_800)
        guard tickWidth > 0, count > 0 else { return 0..<0 }
        let perScreen = Int(ceil(PrototypeLayout.viewportSeconds(for: width) / 1_800))
        let live = Int(max(0, timelineOffset) / tickWidth)
        let anchor = tickAnchor.map { Int(max(0, $0) / tickWidth) } ?? live
        // A screen behind and two ahead of the anchor; the live offset only needs its own screen (and the next label)
        // covered, so one page either way from rest keeps the same labels.
        let lower = min(count, max(0, min(anchor - perScreen, live)))
        return lower..<min(count, max(lower, anchor + perScreen * 2 + 1, live + perScreen + 1))
    }

    /// The day at the visible timeline's leading edge, when it isn't today.
    private var visibleDay: Date? {
        let seconds = timelineOffset / PrototypeLayout.timelineX(1, for: width)
        let leading = start.addingTimeInterval(seconds.isFinite ? TimeInterval(seconds) : 0)
        return calendar.isDate(leading, inSameDayAs: now) ? nil : leading
    }

    /// The rows' leading-edge flag and width, so the first time label softens with the rows once the guide has paged.
    /// The trailing edge is rows only: no ruler label sits there.
    private var horizontalFade: (leading: CGFloat, trailing: CGFloat) {
        #if !os(tvOS)
        let continuous = PrototypeScrollFade(
            before: timelineOffset,
            after: PrototypeLayout.maximumTimelineOffset(for: width, span: span) - timelineOffset,
            distance: PrototypeLayout.horizontalFade)
        return (continuous.leading, continuous.trailing)
        #else
        let fade = PrototypeGuideEdgeFade(
            logicalOffset: timelineOffset,
            maximumOffset: PrototypeLayout.maximumTimelineOffset(for: width, span: span))
        return fade.rulerStrengths
        #endif
    }
}

struct PrototypeNowMarker: View {
    #if os(iOS)
    // Small enough to sit inside the touch ruler, under its times, instead of
    // hanging down over the first row.
    static let size = CGSize(width: 12, height: 7)
    static let rulerOffset: CGFloat = 0
    #else
    static let size = CGSize(width: 20, height: 12)
    static let rulerOffset = PrototypeLayout.gap
    #endif
    let start: Date
    let now: Date
    let timelineOffset: CGFloat
    var viewportSeconds: TimeInterval = 7_200
    let timelineWidth: CGFloat
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            // Use the row's time scale, not the ruler's in-flight presentation width.
            let x = timelineWidth * now.timeIntervalSince(start) / viewportSeconds - timelineOffset
            if x >= 0, x <= geometry.size.width {
                Image(systemName: "arrowtriangle.down.fill")
                    .resizable()
                    .foregroundStyle(palette.primaryText)
                    .frame(width: Self.size.width, height: Self.size.height)
                    .shadow(color: .black.opacity(contrast == .increased ? 0.95 : 0.65), radius: 1, y: 1)
                    // The guide animates its origin. Don't interpolate this local offset a second time.
                    .transformEffect(CGAffineTransform(translationX: x - Self.size.width / 2, y: 0))
            }
        }
        .frame(height: Self.size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PrototypeElapsedProgramFill: View {
    let elapsedWidth: CGFloat
    @Environment(\.isFocused) private var isFocused
    @Environment(\.prototypeGuideFocusLit) private var focusLit
    private var focused: Bool { focusLit ?? isFocused }
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    var body: some View {
        #if os(tvOS)
        PrototypeProgramProgressShading(
            elapsedWidth: elapsedWidth, dimsRemaining: focused && focusStyle.usesSystemEffect
        )
        #else
        PrototypeProgramProgressShading(elapsedWidth: elapsedWidth, dimsRemaining: false)
        #endif
    }
}

struct PrototypeProgramProgressShading: View {
    let elapsedWidth: CGFloat
    let dimsRemaining: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, max(0, elapsedWidth))
            if width > 0 {
                Rectangle()
                    .fill(dimsRemaining
                        ? Color.black.opacity(contrast == .increased ? 0.3 : 0.22)
                        : palette.primaryText.opacity(contrast == .increased ? 0.16 : 0.08))
                    .frame(width: dimsRemaining ? geometry.size.width - width : width,
                           height: geometry.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: dimsRemaining ? .trailing : .leading)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: PrototypeLayout.programRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PrototypeGuideRow: View {
    let channel: LiveTVPrototypeChannel
    var section: LiveTVGuideSection = .channels
    let programs: [LiveTVPrototypeProgram]
    let start: Date
    let now: Date
    let width: CGFloat
    var span: TimeInterval = PrototypeLayout.timelineSpanSeconds
    let timeline: PrototypeTimelineScroll
    let focus: FocusState<PrototypeBrowseFocus?>.Binding
    let railActive: Bool
    let returnTarget: PrototypeBrowseFocus?
    let favorite: Bool
    let playing: Bool
    let toggleFavorite: () -> Void
    let tune: () -> Void
    let details: (LiveTVPrototypeProgram) -> Void
    let controls: () -> Void
    let top: () -> Void
    let goToNow: () -> Void
    var focusChanged: (PrototypeBrowseFocus, Bool) -> Void = { _, _ in }
    var sources: () -> Void = {}
    var guideTime: () -> Void = {}
    var hide: (() -> Void)?
    var guideGapState: LiveTVGuideGapState?
    var selectionAction: LocalizedStringResource?
    var selectionMarked = false
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    /// What the viewer picked by touch, which has no focus to show it with.
    var selectedTarget: PrototypeBrowseFocus?
    var selectForPreview: (() -> Void)?
    var onChannelSelect: (() -> Void)?
    var onProgramHold: ((LiveTVPrototypeProgram?, CGRect) -> Void)?
    /// Select on a later programme (G7). Nil keeps Select opening its details.
    var onProgramRemind: ((LiveTVPrototypeProgram) -> Void)?
    /// The programmes of this row that have a reminder.
    var reminderProgramIDs: Set<String> = []
    /// The programmes of this row the open search names (`LiveTVSearchGuide`): their cells are marked.
    var searchMatchIDs: Set<String> = []
    #if os(tvOS)
    /// Set once a hold fires, so the release that follows doesn't also act as a tap.
    @State private var holdConsumedSelect = false
    #endif
    @ScaledMetric(relativeTo: .subheadline) private var scaledRowHeight: CGFloat = PrototypeLayout.rowHeight

    private var rowHeight: CGFloat {
        PrototypeLayout.rowHeight(for: width, scaledHeight: scaledRowHeight)
    }

    private var currentLibraryItem: LibraryChannelItem? {
        guard channel.source == .plozz else { return nil }
        return programs.first { $0.start <= now && now < $0.end }?.libraryItem
    }

    private func isFocusDisabled(_ target: PrototypeBrowseFocus) -> Bool {
        #if os(iOS)
        // Directional-entry gates exist for the remote; disabling cells here
        // would silently swallow taps after the toolbar or search had focus.
        return false
        #else
        return railActive && returnTarget != target
        #endif
    }

    #if os(tvOS)
    enum Plane { case stationary, programmes }
    var plane: Plane = .stationary
    func inPlane(_ plane: Plane) -> Self {
        var copy = self
        copy.plane = plane
        return copy
    }
    #endif

    var body: some View {
        #if os(tvOS)
        if plane == .programmes { programmes }
        else { stationary }
        #else
        stationary
        #endif
    }

    private var stationary: some View {
        // These metrics depend on the row's geometry, not on the timeline page or slot.
        let timelineWidth = PrototypeLayout.timelineWidth(for: width)
        let viewportSeconds = PrototypeLayout.viewportSeconds(for: width)
        let cellGap = PrototypeLayout.cellGap
        return HStack(spacing: PrototypeLayout.columnGap) {
            PrototypeGuideStation(
                channel: channel, section: section,
                favorite: favorite, playing: playing, tune: tune, toggleFavorite: toggleFavorite,
                controls: controls, top: top, height: rowHeight,
                width: PrototypeLayout.stationWidth(for: width),
                focusChanged: { focusChanged(channelFocus, $0) },
                sources: sources, guideTime: programs.isEmpty ? nil : guideTime, hide: hide,
                selectionAction: selectionAction, selectionMarked: selectionMarked,
                libraryItem: currentLibraryItem, openLibraryItem: openLibraryItem,
                selectForPreview: selectForPreview, onSelect: onChannelSelect,
                onHold: onProgramHold.map { hold in { frame in hold(nil, frame) } }
            )
                .frame(width: PrototypeLayout.stationWidth(for: width))
                .focused(focus, equals: channelFocus)
                .prototypeFocusGate(isFocusDisabled(channelFocus))
            if programs.isEmpty {
                channelContent(
                    elapsedWidth: timelineWidth * now.timeIntervalSince(start) / viewportSeconds,
                    followsTimeline: true, viewportWidth: timelineWidth
                )
                    .frame(maxWidth: .infinity)
                    #if os(tvOS)
                    .padding(.trailing, cellGap)
                    #endif
            }
            #if os(iOS)
            if !programs.isEmpty {
                PrototypeTouchSynchronizedTimeline(
                    timeline: timeline,
                    isFocusedRow: focus.wrappedValue?.rowID == channelFocus.rowID,
                    viewportWidth: timelineWidth,
                    maximumOffset: max(0, PrototypeLayout.timelineContentWidth(for: width, span: span) - timelineWidth)
                ) { programmes }
                    .frame(width: timelineWidth, height: rowHeight)
            }
            #endif
        }
        .frame(height: rowHeight)
    }

    /// The programme cells at the full timeline width. On tvOS the native guide list scrolls this plane and the touch
    /// guide scrolls it in its own row. Only programmes near the viewport are built, because focus can't move to cells
    /// that haven't been made.
    private var programmes: some View {
        let timelineWidth = PrototypeLayout.timelineWidth(for: width)
        let viewportSeconds = PrototypeLayout.viewportSeconds(for: width)
        let cellGap = PrototypeLayout.cellGap
        return HStack(spacing: 0) {
            if !programs.isEmpty {
                ForEach(timelineItems(timelineWidth: timelineWidth, viewportSeconds: viewportSeconds)) { item in
                    if let slot = item.slot {
                        let gap = min(cellGap, item.width / 4)
                        let elapsed = timelineWidth * now.timeIntervalSince(slot.start) / viewportSeconds
                        if let program = slot.program {
                            programCell(
                                program, slot: slot, slotWidth: item.width, trailingGap: gap, elapsedWidth: elapsed)
                        } else if !Self.drawsGapCell(isEventSlot: channel.eventSlot != nil) {
                            // An event slot's single programme is all its row has: the time around it is left empty, as in the
                            // mockup (a row draws only its programmes), not filled with "No guide information".
                            Color.clear.frame(width: item.width, height: rowHeight)
                        } else {
                            channelContent(
                                slotID: slot.id,
                                elapsedWidth: elapsed, cellWidth: item.width - gap, viewportWidth: timelineWidth
                            )
                                .frame(width: item.width - gap)
                                .padding(.trailing, gap)
                                .frame(width: item.width, height: rowHeight)
                                .programSlotClip()
                        }
                    } else {
                        Color.clear.frame(width: item.width, height: rowHeight)
                    }
                }
            }
        }
        .frame(width: PrototypeLayout.timelineContentWidth(for: width, span: span), height: rowHeight)
    }

    private var channelFocus: PrototypeBrowseFocus {
        .channel(channel.id, section: section)
    }

    /// Where a slot starts on the full timeline (the `programmes` plane), leading-relative.
    private func cellX(of slot: LiveTVGuideSlot) -> CGFloat {
        let seconds = PrototypeLayout.viewportSeconds(for: width)
        guard seconds > 0 else { return 0 }
        return PrototypeLayout.timelineWidth(for: width) * slot.start.timeIntervalSince(start) / seconds
    }

    /// Whether the time with no listing draws a "No guide information" cell. Not on an event slot's row: its one programme is
    /// all the row has, and the mockup draws nothing around it.
    static func drawsGapCell(isEventSlot: Bool) -> Bool { !isEventSlot }

    private struct TimelineItem: Identifiable {
        let id: String
        let slot: LiveTVGuideSlot?
        let width: CGFloat
    }

    /// The row's slots within a screen either side of the visible one, with
    /// the rest collapsed into spacers. The window moves a screen at a time,
    /// so scrolling rebuilds rows only when it crosses into the next screen.
    private func timelineItems(timelineWidth: CGFloat, viewportSeconds: TimeInterval) -> [TimelineItem] {
        let slots = Self.drawnSlots(programs: programs, start: start, span: span, width: width)
        func slotWidth(_ slot: LiveTVGuideSlot) -> CGFloat {
            timelineWidth * slot.end.timeIntervalSince(slot.start) / viewportSeconds
        }
        guard timeline.pageWidth > 0 else {
            return slots.map { TimelineItem(id: $0.id, slot: $0, width: slotWidth($0)) }
        }
        let windowStart = start.addingTimeInterval(Double(timeline.page - 1) * viewportSeconds)
        let windowEnd = start.addingTimeInterval(Double(timeline.page + 3) * viewportSeconds)
        // The tvOS glass guide navigates natively (`PrototypeNativeGuideList`), so the full window is kept, as upstream
        // does for native navigation.
        var items: [TimelineItem] = []
        var skipped: CGFloat = 0
        for slot in slots {
            let nearby = slot.end > windowStart && slot.start < windowEnd
            // The current programme is where vertical moves and restoration land.
            let current = slot.start <= now && now < slot.end
            if nearby || current {
                if skipped > 0 {
                    items.append(TimelineItem(id: "skipped-before-\(slot.id)", slot: nil, width: skipped))
                    skipped = 0
                }
                items.append(TimelineItem(id: slot.id, slot: slot, width: slotWidth(slot)))
            } else {
                skipped += slotWidth(slot)
            }
        }
        if skipped > 0 { items.append(TimelineItem(id: "skipped-end", slot: nil, width: skipped)) }
        return items
    }

    private func programFocus(_ id: String) -> PrototypeBrowseFocus {
        .program(channelID: channel.id, programID: id, section: section)
    }

    private func channelContent(
        slotID: String? = nil, elapsedWidth: CGFloat = 0, followsTimeline: Bool = false,
        cellWidth: CGFloat? = nil, viewportWidth: CGFloat
    ) -> some View {
        let target = PrototypeBrowseFocus.channelContent(channel.id, slotID: slotID, section: section)
        return Button {
            #if os(iOS)
            focusChanged(target, true)
            if selectionAction != nil { tune() }
            else { selectForPreview?() }
            #else
            if consumeHold() { return }
            tune()
            #endif
        } label: {
            PrototypeGuideGap(
                channelName: channel.name, height: rowHeight,
                cellWidth: cellWidth, isIdleEvent: channel.eventSlot?.isIdle == true
            )
                .frame(maxWidth: .infinity)
                #if !os(tvOS)
                .background {
                    if followsTimeline {
                        PrototypeTimelineReader(timeline: timeline) { offset, _ in
                            PrototypeElapsedProgramFill(elapsedWidth: elapsedWidth - offset)
                        }
                    }
                }
                #endif
                .contentShape(Rectangle())
        }
        #if os(tvOS)
        .buttonStyle(PrototypeGuideCellStyle(
            tone: .noData, cellWidth: cellWidth ?? viewportWidth, elapsedWidth: 0,
            focusChanged: { focusChanged(target, $0) }))
        .holdsForPresentation(onProgramHold.map { hold in { frame in hold(nil, frame) } }, consumed: $holdConsumedSelect)
        #else
        .buttonStyle(PrototypeGuideCellStyle(
            tone: .noData, cellWidth: cellWidth ?? viewportWidth, elapsedWidth: 0,
            selected: selectedTarget == target, focusChanged: { focusChanged(target, $0) }))
        #endif
        #if os(tvOS)
        .focusEffectDisabled()
        #endif
        .focused(focus, equals: target)
        .zIndex(focus.wrappedValue == target ? 1 : 0)
        .prototypeFocusGate(isFocusDisabled(target))
        .accessibilityLabel(Text(channel.name))
        .accessibilityValue(guideGapState.flatMap {
            $0 == .loading || $0 == .unrequested || $0 == .failed ? nil : Text($0.title)
        } ?? Text(verbatim: ""))
        .accessibilityHint(Text(selectionAction ?? "Play channel"))
        .accessibilityAddTraits(selectionMarked ? .isSelected : [])
        .accessibilityIdentifier("live-tv-channel-content-\(section.rawValue)-\(channel.number)-\(slotID ?? "whole")")
        .optionalContextMenu(isAttached: onProgramHold == nil) {
            PrototypeChannelActions(
                favorite: favorite, play: tune, toggleFavorite: toggleFavorite, hide: hide,
                primaryTitle: selectionAction ?? "Play channel", isSelection: selectionAction != nil,
                libraryItem: currentLibraryItem, openLibraryItem: openLibraryItem, channel: channel)
            Button("Search channels", systemImage: "magnifyingglass", action: controls)
            Button(action: sources) {
                Label {
                    Text(SettingsCopy.tvSources)
                } icon: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
            }
            Button("Back to top", systemImage: "arrow.up.to.line", action: top)
        }
    }

    /// One programme cell. Touch and the classic TV guide keep the outlined,
    /// padded button; the tvOS Liquid Glass guide tones the cell by the clock.
    private func programCell(
        _ program: LiveTVPrototypeProgram, slot: LiveTVGuideSlot, slotWidth: CGFloat, trailingGap: CGFloat, elapsedWidth: CGFloat
    ) -> some View {
        let cell = slotWidth - trailingGap
        return Button {
            #if os(tvOS)
            if consumeHold() { return }
            #endif
            activate(program)
        } label: {
            #if os(tvOS)
            // A programme that began before the visible edge keeps its title on screen: it starts at the edge.
            PrototypeTimelineReader(timeline: timeline) { offset, shiftAnimation in
                let lead = PrototypeGuideCellMetrics.titleLead(offset: offset, cellX: cellX(of: slot), cellWidth: cell)
                PrototypeGuideCellTitle(
                    program: program, now: now, cellWidth: cell - lead, channelIsPlaying: playing,
                    reminder: onProgramRemind == nil ? nil : .init(isSet: reminderProgramIDs.contains(program.id)))
                    .padding(.leading, lead)
                    // The title slides to the edge on the shift's own curve, in step with the cell moving under it.
                    .animation(shiftAnimation, value: lead)
            }
                .padding(.horizontal, PrototypeLayout.cellInset)
                .frame(width: cell, height: PrototypeLayout.programHeight(in: rowHeight), alignment: .leading)
            #else
            // The tvOS glass cell's title: toned by the clock, the playing bars, and the reminder at the trailing edge.
            PrototypeGuideCellTitle(
                program: program, now: now, cellWidth: cell - PrototypeGuideCellMetrics.titleInset * 2, channelIsPlaying: playing,
                reminder: onProgramRemind == nil || !reminderProgramIDs.contains(program.id) ? nil : .init(isSet: true))
            .padding(.horizontal, min(PrototypeGuideCellMetrics.titleInset, slotWidth / 4))
            .frame(
                width: cell,
                height: PrototypeLayout.programHeight(in: rowHeight),
                alignment: .leading
            )
            .clipped()
            #endif
        }
        #if os(tvOS)
        .buttonStyle(PrototypeGuideCellStyle(
            tone: PrototypeGuideTone(program: program, now: now), cellWidth: cell, elapsedWidth: elapsedWidth,
            clipsLeading: PrototypeGuideCellMetrics.continuesBeforeWindow(programStart: program.start, slotStart: slot.start),
            focusChanged: { focusChanged(programFocus(program.id), $0) }))
        .holdsForPresentation(onProgramHold.map { hold in { frame in hold(program, frame) } }, consumed: $holdConsumedSelect)
        #else
        .buttonStyle(PrototypeGuideCellStyle(
            tone: PrototypeGuideTone(program: program, now: now), cellWidth: cell, elapsedWidth: elapsedWidth,
            clipsLeading: PrototypeGuideCellMetrics.continuesBeforeWindow(programStart: program.start, slotStart: slot.start),
            selected: selectedTarget == programFocus(program.id),
            focusChanged: { focusChanged(programFocus(program.id), $0) }))
        #endif
        .focusEffectDisabled()
        .overlay {
            if searchMatchIDs.contains(program.id) {
                PrototypeSearchGuideMark()
            }
        }
        .padding(.vertical, PrototypeLayout.programInset)
        .padding(.trailing, trailingGap)
        .frame(width: slotWidth, height: rowHeight)
        .programSlotClip()
        .focused(focus, equals: programFocus(program.id))
        .accessibilityIdentifier("live-tv-programme-\(program.id)")
        .disabled(isFocusDisabled(programFocus(program.id)))
        .optionalContextMenu(isAttached: onProgramHold == nil) {
            Button("Program details", systemImage: "info.circle") { details(program) }
            // G7 by touch: a programme that starts later can be remembered (or its reminder removed) from its menu.
            if selectionAction == nil, let onProgramRemind, LiveTVProgramPhase(program: program, now: now) == .upcoming {
                let isSet = reminderProgramIDs.contains(program.id)
                Button(isSet ? LocalizedStringKey("Remove Reminder") : "Remind Me", systemImage: isSet ? "bell.slash" : "bell") {
                    onProgramRemind(program)
                }
            }
            PrototypeChannelActions(
                favorite: favorite, play: tune, toggleFavorite: toggleFavorite, hide: hide,
                primaryTitle: selectionAction ?? "Play channel", isSelection: selectionAction != nil,
                libraryItem: channel.source == .plozz ? program.libraryItem : nil,
                openLibraryItem: openLibraryItem, channel: channel)
            Button("Search channels", systemImage: "magnifyingglass", action: controls)
            Button(action: sources) {
                Label {
                    Text(SettingsCopy.tvSources)
                } icon: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
            }
            Button("Guide time", systemImage: "calendar", action: guideTime)
            Button("Back to top", systemImage: "arrow.up.to.line", action: top)
            Button("Now", systemImage: "clock", action: goToNow)
        }
    }

    /// True once when a hold has already handled this Select press.
    private func consumeHold() -> Bool {
        #if os(tvOS)
        guard holdConsumedSelect else { return false }
        holdConsumedSelect = false
        TVBackDiagnostics.notice("event=glassInputDropped reason=select-release-after-hold channel=\(channel.id)")
        return true
        #else
        return false
        #endif
    }

    /// The shortest slot drawn: a thinner one is absorbed by a neighbour. On tvOS a cell has to be wide enough to read as a
    /// programme (its gap included), not merely wider than its corner radii; elsewhere it only has to clear the radii.
    static func drawnSlots(
        programs: [LiveTVPrototypeProgram], start: Date, span: TimeInterval, width: CGFloat
    ) -> [LiveTVGuideSlot] {
        #if os(tvOS)
        let minimumWidth = max(PrototypeLayout.rowRadius * 2, PrototypeLayout.minimumCellWidth + PrototypeLayout.cellGap)
        #elseif os(iOS)
        let minimumWidth = PrototypeGuideCellMetrics.minimumCellWidth(
            timelineWidth: PrototypeLayout.timelineWidth(for: width), viewportSeconds: PrototypeLayout.viewportSeconds(for: width))
        #else
        let minimumWidth = PrototypeLayout.rowRadius * 2
        #endif
        let minimumDuration = LiveTVGuideTimeline.minimumDuration(
            viewportSeconds: PrototypeLayout.viewportSeconds(for: width),
            timelineWidth: Double(PrototypeLayout.timelineWidth(for: width)), minimumSlotWidth: Double(minimumWidth))
        #if os(tvOS)
        // A cell narrower than this shows no title (`PrototypeGuideCellMetrics.minimumTitleWidth`).
        let titleDuration = LiveTVGuideTimeline.minimumDuration(
            viewportSeconds: PrototypeLayout.viewportSeconds(for: width),
            timelineWidth: Double(PrototypeLayout.timelineWidth(for: width)),
            minimumSlotWidth: Double(PrototypeGuideCellMetrics.minimumTitleWidth + PrototypeLayout.cellGap))
        #elseif os(iOS)
        // Back-to-back airings too narrow for their title are drawn as one titled cell, as on tvOS.
        let titleDuration = LiveTVGuideTimeline.minimumDuration(
            viewportSeconds: PrototypeLayout.viewportSeconds(for: width),
            timelineWidth: Double(PrototypeLayout.timelineWidth(for: width)),
            minimumSlotWidth: Double(PrototypeGuideCellMetrics.minimumTitleWidth
                + PrototypeGuideCellMetrics.titleInset * 2 + PrototypeLayout.cellGap))
        #else
        let titleDuration: TimeInterval = 0
        #endif
        return LiveTVGuideTimeline.slots(
            programs: programs, from: start, to: start.addingTimeInterval(span), minimumDuration: minimumDuration,
            titleDuration: titleDuration)
    }

    /// Touch selects the info bar and starts the channel's inline preview.
    /// Explicit Watch and the remote's Select still open fullscreen.
    private func activate(_ program: LiveTVPrototypeProgram) {
        #if os(iOS)
        if selectionAction == nil {
            focusChanged(programFocus(program.id), true)
            selectForPreview?()
            return
        }
        #endif
        open(program)
    }

    private func open(_ program: LiveTVPrototypeProgram) {
        switch LiveTVGuideCellSelection.action(for: program, now: now, picksChannel: selectionAction != nil) {
        case .tune: tune()
        case .details:
            // G7: a programme that starts later is remembered (or its reminder removed) instead of opened.
            if let onProgramRemind { onProgramRemind(program) } else { details(program) }
        case .nothing: break
        }
    }
}

struct PrototypeGuideStation: View {
    let channel: LiveTVPrototypeChannel
    let section: LiveTVGuideSection
    let favorite: Bool
    let playing: Bool
    let tune: () -> Void
    let toggleFavorite: () -> Void
    let controls: () -> Void
    let top: () -> Void
    var height: CGFloat? = nil
    var width: CGFloat? = nil
    var focusChanged: ((Bool) -> Void)?
    var sources: () -> Void = {}
    var guideTime: (() -> Void)?
    var hide: (() -> Void)?
    var selectionAction: LocalizedStringResource?
    var selectionMarked = false
    var libraryItem: LibraryChannelItem?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var selectForPreview: (() -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    /// Select on the plate, when the presentation owner replaces the channel menu.
    var onSelect: (() -> Void)?
    /// G9: Hold Select on the plate, when the presentation owner opens the filter list from anywhere in the guide.
    var onHold: ((CGRect) -> Void)?
    #if os(tvOS)
    /// Set once a hold fires, so the release that follows doesn't also open the channel panel.
    @State private var holdConsumedSelect = false
    #endif

    var body: some View {
        Group {
            if selectionAction != nil {
                Button(action: tune) { stationLabel }
                    .contextMenu {
                        PrototypeChannelActions(
                            favorite: favorite, play: tune, toggleFavorite: toggleFavorite, hide: hide,
                            primaryTitle: selectionAction ?? "Play channel", isSelection: true, channel: channel)
                    }
            } else if let onSelect {
                Button {
                    #if os(tvOS)
                    if holdConsumedSelect { holdConsumedSelect = false; return }
                    #endif
                    onSelect()
                } label: { stationMark }
                #if os(tvOS)
                .holdsForPresentation(onHold, consumed: $holdConsumedSelect)
                #endif
            } else if let selectForPreview {
                Button {
                    focusChanged?(true)
                    selectForPreview()
                } label: {
                    stationLabel
                }
                .contextMenu { channelActions }
            } else {
                Menu {
                    channelActions
                } label: {
                    stationLabel
                }
            }
        }
        #if os(tvOS)
        .buttonStyle(PrototypeGuidePlateStyle(focusChanged: focusChanged))
        .focusEffectDisabled()
        #else
        .modifier(PrototypeGuideStationStyle(focusChanged: focusChanged))
        #endif
        .accessibilityLabel(Text(channel.name))
        .accessibilityValue(Text("Channel \(channel.number)"))
        .accessibilityHint(Text(selectionAction ?? (selectForPreview == nil ? "Channel actions" : "Play channel")))
        .accessibilityAddTraits(playing || selectionMarked ? .isSelected : [])
        .accessibilityIdentifier("live-tv-channel-\(section.rawValue)-\(channel.number)")
    }

    private var channelActions: some View {
        Group {
            PrototypeChannelActions(
                favorite: favorite, play: tune, toggleFavorite: toggleFavorite, hide: hide,
                libraryItem: libraryItem, openLibraryItem: openLibraryItem, channel: channel
            )
            Divider()
            Button("Search channels", systemImage: "magnifyingglass", action: controls)
            Button(action: sources) {
                Label {
                    Text(SettingsCopy.tvSources)
                } icon: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
            }
            if let guideTime {
                Button("Guide time", systemImage: "calendar", action: guideTime)
            }
            Button("Back to top", systemImage: "arrow.up.to.line", action: top)
        }
    }

    /// The tvOS Liquid Glass plate draws its own focus (`PrototypeGuidePlateStyle`), so the plate itself is the
    /// label on every platform.
    private var stationLabel: some View { stationMark }

    @ViewBuilder
    private var stationMark: some View {
        #if os(tvOS)
        PrototypeGuidePlateContent(
            channel: channel,
            size: CGSize(
                width: width ?? PrototypeLayout.stationColumnWidth, height: height ?? PrototypeLayout.rowHeight)
        )
        .overlay(alignment: .topTrailing) { selectionBadge }
        #else
        PrototypeStationMark(
            channel: channel,
            plateSize: CGSize(
                width: width ?? PrototypeLayout.stationColumnWidth, height: height ?? PrototypeLayout.rowHeight
            ),
            cornerRadius: PrototypeLayout.rowRadius,
            contentInset: PrototypeLayout.guideStationArtworkInset,
            horizontalContentInset: PrototypeLayout.guideStationHorizontalArtworkInset,
            usesControlBackground: usesNativeStationBackground,
            usesBareLogo: true,
            usesSyncedMarks: true
        )
        .clipped()
        .overlay(alignment: .topTrailing) { selectionBadge }
        #endif
    }

    @ViewBuilder
    private var selectionBadge: some View {
        if selectionMarked {
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.8))
                .padding(10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var usesNativeStationBackground: Bool {
        #if os(tvOS)
        focusStyle.usesSystemEffect
        #else
        false
        #endif
    }
}

private struct PrototypeChannelActions: View {
    let favorite: Bool
    let play: () -> Void
    let toggleFavorite: () -> Void
    let hide: (() -> Void)?
    var primaryTitle: LocalizedStringResource = "Play channel"
    var isSelection = false
    var libraryItem: LibraryChannelItem?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    /// The channel the menu is for; "Change Logo…" is offered when the host can change it.
    var channel: LiveTVPrototypeChannel?
    @Environment(\.renameGuideChannel) private var renameChannel
    @Environment(\.changeChannelLogo) private var changeLogo
    @Environment(\.showGuideChannelDetails) private var showDetails
    @Environment(\.addGuideChannelToMultiview) private var addToMultiview
    @Environment(LiveTVPrototypeModel.self) private var logoModel: LiveTVPrototypeModel?

    var body: some View {
        Button(action: play) {
            Label {
                Text(primaryTitle)
            } icon: {
                Image(systemName: isSelection ? "rectangle.split.2x2" : "play.fill")
            }
        }
        if !isSelection, let addToMultiview {
            Button("Add to Multiview", systemImage: "square.grid.2x2", action: addToMultiview)
        }
        Button(
            favorite ? "Remove from Favorites" : "Add to Favorites",
            systemImage: favorite ? "star.slash" : "star", action: toggleFavorite
        )
        if !isSelection, let channel, let showDetails {
            Button("Channel Details", systemImage: "info.circle") { showDetails(channel) }
        }
        if !isSelection, let libraryItem, let openLibraryItem {
            LibraryChannelNavigationButton(item: libraryItem, action: openLibraryItem)
        }
        if !isSelection, let channel, channel.source == .iptv, let renameChannel {
            Button("Rename Channel…", systemImage: "pencil") { renameChannel(channel) }
        }
        if !isSelection, let channel, let changeLogo, logoModel?.canChangeLogo(of: channel) == true {
            Button("Change Logo…", systemImage: "photo") { changeLogo(channel) }
        }
        if let hide {
            Button("Hide channel", systemImage: "eye.slash", action: hide)
        }
    }
}

struct PrototypeProgramLabel: View {
    let program: LiveTVPrototypeProgram
    let now: Date
    var availableWidth: CGFloat? = nil
    /// A reminder is set for this programme: a bell leads its title (the tvOS cell's bell).
    var hasReminder = false
    @ScaledMetric(relativeTo: .subheadline) private var minimumTitleWidth: CGFloat = 44
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = PrototypeLayout.guideFontSize

    var body: some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
            if let availableWidth, availableWidth < minimumTitleWidth {
                Image(systemName: "ellipsis").font(.caption)
            } else {
                HStack(spacing: 4) {
                    if hasReminder {
                        Image(systemName: "bell.fill")
                            .font(.system(size: fontSize * 0.8))
                            .foregroundStyle(.tint)
                            .accessibilityLabel(Text("Reminder Set"))
                    }
                    Text(program.title).font(.system(size: fontSize, weight: .regular))
                        .lineLimit(availableWidth == nil ? 2 : 1)
                }
            }
            if availableWidth == nil {
                Text(program.start, format: .dateTime.hour().minute())
                    .font(.caption.monospacedDigit()).opacity(0.7)
                    .lineLimit(1)
            }
            if availableWidth == nil, program.start <= now && now < program.end {
                ProgressView(value: program.progress(at: now)).tint(ThemePalette.brandBlue)
                    .accessibilityLabel("Program progress")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(program.title))
        .accessibilityValue(
            Text("\(program.start, format: .dateTime.hour().minute()) to \(program.end, format: .dateTime.hour().minute())")
        )
    }
}

struct PrototypeGuideGap: View {
    let channelName: String
    let height: CGFloat
    /// The tvOS cell's width; the "No guide information" title hides below 110 pt.
    var cellWidth: CGFloat?
    /// An event slot with no event: the cell says so instead of "No guide information".
    var isIdleEvent = false
    @Environment(\.themePalette) private var palette
    @Environment(\.isFocused) private var isFocused
    @Environment(\.prototypeGuideFocusLit) private var focusLit
    private var focused: Bool { focusLit ?? isFocused }
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = PrototypeLayout.guideFontSize
    var body: some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
            #if os(tvOS)
            if PrototypeGuideCellMetrics.showsTitle(cellWidth: cellWidth ?? .infinity) {
                Text(isIdleEvent ? "No event" : "No guide information")
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(PrototypeGuideCellTitle.ink(tone: .ended, focused: focused).opacity(isIdleEvent && !focused ? 0.7 : 1))
                    .lineLimit(1)
            }
            #else
            Text(channelName)
                .font(.system(size: fontSize, weight: .medium))
                // The glass cell's quiet ink, black on its selected white card.
                .foregroundStyle(PrototypeGuideCellTitle.ink(tone: .noData, focused: focused))
                .lineLimit(2)
            #endif
        }
        .padding(.horizontal, PrototypeLayout.cellInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .accessibilityHint("No program listing for this time.")
    }
}

/// Observes horizontal position without driving a scroll view. The ruler reads
/// the live value; rows and data requests subscribe to page and block changes.
@MainActor
@Observable
final class PrototypeTimelineScroll {
    var offset: CGFloat { didSet { updatePage() } }
    /// Which screen-width of the timeline the leading edge is on. Rows build
    /// their cells around it, so they rebuild per screen rather than per frame.
    private(set) var page = 0
    private(set) var atLeadingEdge = true
    /// How the ruler follows the offset: the guide's ~100 ms shift, or not at all (jumps, Reduce Motion, touch).
    private(set) var shiftAnimation: Animation?
    /// The visible timeline's width; zero builds every cell.
    @ObservationIgnored var pageWidth: CGFloat = 0 { didSet { updatePage() } }
    /// Programme time one page spans.
    @ObservationIgnored var pageSeconds: TimeInterval = 0 { didSet { updatePage() } }
    /// Which six-hour block the leading edge is in; guide listings load around it.
    private(set) var block = 0
    @ObservationIgnored var settled: ((CGFloat) -> Void)?
    /// Called during motion to prefetch the next timeline block.
    @ObservationIgnored var moved: ((CGFloat) -> Void)?
    /// Every offset change, with whether it is the guide's animated shift: the tvOS ruler follows the timeline here,
    /// outside SwiftUI, so a page move renders nothing.
    @ObservationIgnored var offsetChanged: ((CGFloat, Bool) -> Void)?
    /// The offset, read without observing it.
    var untrackedOffset: CGFloat { _offset }
    @ObservationIgnored private var commit: Task<Void, Never>?

    init(offset: CGFloat = 0) {
        self.offset = offset
        self.atLeadingEdge = offset <= 0
    }

    private func updatePage() {
        let leading = offset <= 0
        if atLeadingEdge != leading { atLeadingEdge = leading }
        let next = pageWidth > 0 ? Int(max(0, offset) / pageWidth) : 0
        if next != page { page = next }
        let seconds = pageWidth > 0 ? Double(max(0, offset) / pageWidth) * pageSeconds : 0
        let nextBlock = Int(seconds / PrototypeLayout.timelineSpanSeconds)
        if nextBlock != block { block = nextBlock }
    }

    func reset(to value: CGFloat, animated: Bool = false) {
        commit?.cancel()
        commit = nil
        shiftAnimation = animated ? PrototypeLayout.timelineShiftAnimation : nil
        offset = value
        offsetChanged?(value, animated)
    }

    /// Publishes the scroll owner's position, then commits it after movement stops.
    func scrolled(to value: CGFloat, animated: Bool = false) {
        shiftAnimation = animated ? PrototypeLayout.timelineShiftAnimation : nil
        offset = value
        offsetChanged?(value, animated)
        moved?(value)
        commit?.cancel()
        commit = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.settled?(self.offset)
        }
    }

    func stop() {
        commit?.cancel()
        commit = nil
        settled = nil
        moved = nil
        offsetChanged = nil
    }
}

#if os(tvOS) || os(iOS)
/// Fits the native guide list to whole rows in the height it is offered, top-aligned.
///
/// One structure whether or not it is fitting: the guide moves on and off the glass sheet when a picture mounts
/// under it (Watch), and a branch here would rebuild the list, dropping its scroll position and focus.
struct PrototypeWholeGuideRows: ViewModifier {
    let isActive: Bool
    let pitch: CGFloat
    let gap: CGFloat
    var maxRows: Int?
    /// The height offered to the list, as it changes.
    var roomChanged: ((CGFloat) -> Void)?

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content
                .frame(height: isActive
                    ? PrototypeGuideCollectionLayout.wholeRowsHeight(
                        available: geometry.size.height, pitch: pitch, gap: gap, maxRows: maxRows)
                    : nil)
                // Where the rows end, for the glass behind them (`PrototypeGuideBacking`).
                .anchorPreference(key: PrototypeGuideListBoundsKey.self, value: .bounds) { $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { roomChanged?($0) })
    }
}
#endif

/// Reads the live offset in its own view, keeping the dependency out of the
/// caller's body.
struct PrototypeTimelineReader<Content: View>: View {
    let timeline: PrototypeTimelineScroll
    @ViewBuilder let content: (CGFloat, Animation?) -> Content

    var body: some View { content(timeline.offset, timeline.shiftAnimation) }
}

#if os(iOS)
/// On iPhone and iPad, the dragged row publishes movement and the other touch
/// scrollers follow it without feeding back.
private struct PrototypeTouchSynchronizedTimeline<Content: View>: View {
    let timeline: PrototypeTimelineScroll
    let isFocusedRow: Bool
    let viewportWidth: CGFloat
    let maximumOffset: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var position = ScrollPosition(x: 0)
    @State private var tracking = Tracking()
    @State private var isDragging = false
    @Environment(\.liveTVGuideMotion) private var guideMotion

    private final class Tracking {
        var current: CGFloat = 0
        var synchronizationTarget: CGFloat?
    }

    var body: some View {
        ScrollView(.horizontal) {
            content()
        }
        .scrollIndicators(.hidden)
        #if os(tvOS)
        // A focused cell grows and casts its shadow past the row.
        .scrollClipDisabled()
        #endif
        .modifier(PrototypeTouchTimelineEdgeFade(timeline: timeline, maximumOffset: maximumOffset))
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase in
            #if DEBUG && os(iOS)
            GuideFramePacingProbe.shared.noteMotion()
            #endif
            let dragging = phase == .tracking || phase == .interacting || phase == .decelerating
            // Only the row being dragged reports; the rows following it scroll programmatically.
            if dragging != isDragging { guideMotion?.setMoving(dragging, source: "timeline") }
            isDragging = dragging
            if isDragging { tracking.synchronizationTarget = nil }
        }
        .onScrollGeometryChange(for: CGFloat.self) {
            min(max(0, $0.contentOffset.x + $0.contentInsets.leading), maximumOffset)
        } action: { _, value in
            tracking.current = value
            if let target = tracking.synchronizationTarget {
                if abs(target - value) < 1 { tracking.synchronizationTarget = nil }
                return
            }
            guard isFocusedRow || isDragging, abs(timeline.offset - value) >= 1 else { return }
            timeline.scrolled(to: value)
        }
        .modifier(PrototypeTouchTimelineFollower(
            timeline: timeline, viewportWidth: viewportWidth, maximumOffset: maximumOffset,
            synchronize: synchronize
        ))
        .onAppear { synchronize(to: timeline.offset) }
        // A row recycled mid-drag never reports its end; held listings must not wait on it.
        .onDisappear { if isDragging { guideMotion?.setMoving(false, source: "timeline") } }
    }

    private func synchronize(to value: CGFloat) {
        guard abs(tracking.current - value) >= 1 else { return }
        tracking.synchronizationTarget = value
        position.scrollTo(x: value)
    }
}

private struct PrototypeTouchTimelineFollower: ViewModifier {
    let timeline: PrototypeTimelineScroll
    let viewportWidth: CGFloat
    let maximumOffset: CGFloat
    let synchronize: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: timeline.offset) { _, value in synchronize(value) }
            .onChange(of: viewportWidth) { _, _ in
                synchronize(min(timeline.offset, maximumOffset))
            }
    }
}

private struct PrototypeTouchTimelineEdgeFade: ViewModifier {
    let timeline: PrototypeTimelineScroll
    let maximumOffset: CGFloat

    func body(content: Content) -> some View {
        let fade = PrototypeScrollFade(
            before: timeline.offset, after: maximumOffset - timeline.offset,
            distance: PrototypeLayout.horizontalFade
        )
        content.horizontalEdgeFadeMask(
            fadeWidth: PrototypeLayout.horizontalFade,
            verticalOverhang: Self.verticalOverhang,
            leadingStrength: fade.leading,
            trailingStrength: fade.trailing
        )
    }

    private static var verticalOverhang: CGFloat {
        #if os(tvOS)
        // Room for a focused cell's scale and shadow above and below the row.
        PrototypeLayout.rowGap * 3
        #else
        0
        #endif
    }
}
#endif

/// `PrototypeBrowser`'s remembered and confirmed cells. A reference, so a move inside the guide can record them without
/// re-running the browser's body.
@MainActor
final class PrototypeBrowseFocusMemory {
    var lastFocused: PrototypeBrowseFocus?
    var confirmedFocus: PrototypeBrowseFocus?
}

/// The guide's top visible row, observed only by the views that need it.
@MainActor
@Observable
final class PrototypeGuideViewport {
    private(set) var rowID: LiveTVGuideRowID?
    var untracked: LiveTVGuideRowID? { _rowID }
    func setRow(_ row: LiveTVGuideRowID?) { if _rowID != row { rowID = row } }
}

/// Runs the guide's listings loads for the rows in view. A view of its own, so a scroll that changes the top row
/// recomputes the requests (and restarts a load) here, without re-rendering the browser.
struct PrototypeGuideLoads: View {
    struct Requests {
        let server: PrototypeServerGuideWork.Request?
        let cached: PrototypeGuideWindowRequest?
        let library: PrototypeLibraryGuideRequest?
    }

    let viewport: PrototypeGuideViewport
    let requests: (LiveTVGuideRowID?) -> Requests
    let loadSaved: (PrototypeServerGuideRequest?) async -> Void
    let loadServer: (PrototypeServerGuideWork.Request, _ begin: () -> Bool, _ isLatest: () -> Bool) async -> Bool
    let loadRest: (PrototypeServerGuideRequest?) async -> Void
    let loadCached: (PrototypeGuideWindowRequest?) async -> Void
    let loadLibrary: (PrototypeLibraryGuideRequest?) async -> Void
    @State private var work = PrototypeServerGuideWork()
    /// The request whose rows are all in; the rest of the guide fills only while it is still the one in view.
    @State private var completed: PrototypeServerGuideWork.Request?

    var body: some View {
        let current = requests(viewport.rowID)
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: current.server, initial: true) { _, request in work.update(request) }
            // Saved listings follow every row change, even while a download started for earlier rows is running.
            .task(id: current.server) { await loadSaved(current.server?.window) }
            .task(id: work.scheduled) {
                guard let scheduled = work.scheduled else { return }
                let finished = await loadServer(scheduled, { work.begin(scheduled) }, { work.latest == scheduled })
                guard !Task.isCancelled else { return }
                if finished { completed = scheduled }
                work.finish(scheduled)
            }
            .task(id: completed == current.server ? completed : nil) {
                await loadRest(completed == current.server ? completed?.window : nil)
            }
            .task(id: current.cached) { await loadCached(current.cached) }
            .task(id: current.library) { await loadLibrary(current.library) }
    }
}
#endif
