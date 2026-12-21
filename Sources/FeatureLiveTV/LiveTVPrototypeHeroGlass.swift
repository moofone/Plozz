#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

/// What the glass hero and its Smart Guide button need from the screen: plain values and
/// closures, so the hero stays a view and the screen keeps the state.
struct PrototypeGlassHeroInputs {
    /// "My Channels", or the category/filters in effect: the Smart Guide button's name and the caption on the guide's time row.
    var headingTitle: String
    /// A Smart Guide (or category) other than the default My Channels is in effect: the button shows it "switched on".
    var isFiltered = false
    /// The Smart Guide panel is open over the button.
    var isHeadingOpen: Bool
    /// Select on the Smart Guide button: opens the panel.
    var openHeading: () -> Void
    /// Search beside the Smart Guide button: opens the search page (channels and programmes, typed or dictated). Nil: no button.
    var openSearch: (() -> Void)? = nil
    /// Where the Smart Guide button sits on screen (its leading edge and top place the panel that drops from it).
    var reportSmartGuideFrame: ((CGRect) -> Void)? = nil
    /// The guide's focus scope, and whether the Smart Guide button is where focus returns when the panel closes.
    var focusScope: Namespace.ID?
    var prefersFocus = false
    var navigation: PrototypeGuideMenuRowNavigation?
    var isPlaying: Bool
    /// The model's clock: what is on, ended or still to come is derived from it, never from a date captured earlier.
    var now: Date
    var isFavorite: Bool
    var toggleFavorite: () -> Void
    /// Nil hides Multiview (nothing to add to, or already choosing channels).
    var multiview: (() -> Void)?
    var info: () -> Void
    /// The focused programme starts later and has a reminder: the meta line adds a filled bell (no words).
    var hasReminder = false
    /// A picture plays under the guide on its glass sheet: the text column sits on a soft shade (mockup Plozz-like `.herofree`).
    var glassBacking = false
    /// The channel list: no details above the menu row (the focused card says it all), so the row alone sits at the top.
    var hidesDetails = false
    /// The channel's listings are on their way: "No guide information" waits (its line keeps its place, so nothing moves).
    var awaitsListings = false
    /// The Smart Guide button ends the menu row. iOS leaves it out: the navigation bar's Smart Guide title carries the name and
    /// opens the picker, and a phone's row has no room for both.
    var showsSmartGuide = true
    /// The description's two lines (a phone on its side leaves them out: the guide needs the height).
    var showsDescription = true
}

/// The tvOS hero: text and buttons only, upper left, with the Smart Guide's name as a quiet caption at the start of the guide's
/// time row. Nothing connects until Watch.
struct PrototypeGlassHero: View {
    let channel: LiveTVPrototypeChannel?
    let program: LiveTVPrototypeProgram?
    let layout: PrototypePreviewLayout
    let inputs: PrototypeGlassHeroInputs
    let watch: () -> Void
    var watchTitle: LocalizedStringResource?
    @Environment(\.locale) private var locale
    @Environment(\.liveTVGlassLayout) private var glass

    /// The 1080p sizes; the layout tokens scale them (`LiveTVGlassLayout.ui`).
    static let columnWidth: CGFloat = 680
    static let buttonHeight: CGFloat = 60
    /// The action buttons' type (Watch and its time left), shared by the guide's heading pill on the same line.
    static let buttonFontSize: CGFloat = 27
    /// The secondary words' ink beside a button's title ("7m left", the heading's count).
    static let buttonSecondaryOpacity = 0.62
    /// The mockup's hero block ends above the guide's top (`heroBottomGap`, and the sheet's drop while it is shown); the browse layout
    /// adds the section gap.
    static func bottomInset(_ glass: LiveTVGlassLayout) -> CGFloat { glass.guideTop - glass.heroBlockBottom - PrototypeLayout.sectionGap }

    /// The shade behind the text while a picture plays (mockup Plozz-like `.herofree`, the design's default since `hp=1` became the
    /// option): no panel and no edge, a 50% black rounded shape reaching 70 px above/below and 90 px either side of the text, radius
    /// 120 px, blurred 46 px, all at the hero's scale. Static, so nothing samples the picture behind it.
    struct Shade: Equatable {
        var vertical: CGFloat, horizontal: CGFloat, cornerRadius: CGFloat, blur: CGFloat
        static let opacity = 0.5
    }
    static func shade(_ glass: LiveTVGlassLayout) -> Shade {
        Shade(vertical: glass.ui(70), horizontal: glass.ui(90), cornerRadius: glass.ui(120), blur: glass.ui(46))
    }
    /// How far the heading's capsule bottom hangs below the hero block's bottom: down into the guide, centred on its time row.
    static func headingDropPoints(_ glass: LiveTVGlassLayout) -> CGFloat {
        PrototypeGlassHeading.centerY(glass) + glass.ui(PrototypeGlassHeading.height) / 2 - glass.heroBlockBottom
    }
    /// Padding that puts the heading capsule's left edge on screen at the name's line (130 at 1080p), or, on the glass sheet, at the
    /// sheet's own left edge (mockup `leftAt: -20`).
    static func headingLeadingInset(_ layout: PrototypePreviewLayout, glass: LiveTVGlassLayout, onSheet: Bool) -> CGFloat {
        guard onSheet else { return layout.glassHeadingLeadingInset }
        let screenX = glass.leadingInset - PrototypePlayingGlass.sheetPadding * glass.pixelScale
        return screenX - (layout.contentFrame.minX - layout.bounds.minX)
    }

    /// Screen padding that puts the text column's left edge (and the caption's) on the guide's name line: the plates' column.
    static func columnLeadingInset(_ layout: PrototypePreviewLayout, glass: LiveTVGlassLayout) -> CGFloat {
        headingLeadingInset(layout, glass: glass, onSheet: false) + glass.ui(PrototypeGlassHeading.horizontalPadding)
    }

    var body: some View {
        #if os(iOS)
        column
            .frame(maxWidth: max(0, min(glass.ui(Self.columnWidth), layout.contentFrame.width - layout.heroLeadingShift)), alignment: .leading)
            .background { if inputs.glassBacking { backing } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            // iPad: in line with the inset sheet's cells (leading edge, so right-to-left mirrors).
            .padding(.leading, layout.heroLeadingShift)
            .padding(.bottom, Self.mobileBottomGap)
        #else
        ZStack(alignment: .bottom) {
            // The Smart Guide's name at the start of the guide's time row, inside the glass, where the first time was. Quiet text:
            // the Smart Guide button above carries the focus and the VoiceOver label. Placed the same whether or not a picture
            // plays (`glassBacking` only changes the look), so playback doesn't move it.
            PrototypeGlassSmartGuideCaption(title: inputs.headingTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.columnLeadingInset(layout, glass: glass))
                .offset(y: Self.headingDropPoints(glass))
            column
                .frame(width: glass.ui(Self.columnWidth), alignment: .leading)
                .background { if inputs.glassBacking { backing } }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.columnLeadingInset(layout, glass: glass))
        }
        .padding(.bottom, Self.bottomInset(glass))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        #endif
    }

    /// Touch has no focus to light Watch, so it is the white capsule at rest (tvOS lights it by focusing it on entry).
    static var watchIsSolidAtRest: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    /// The touch hero's gap between its buttons and the guide's sheet.
    static let mobileBottomGap: CGFloat = 14

    /// A button's side: the 1080p 60 pt at this layout's scale, and never under the 44 pt touch target on iOS.
    static func buttonSide(_ glass: LiveTVGlassLayout) -> CGFloat {
        #if os(iOS)
        max(44, glass.ui(buttonHeight))
        #else
        glass.ui(buttonHeight)
        #endif
    }

    /// The touch hero's height at `glass`: title, meta line, the description's two lines (when shown) and the buttons, with the
    /// gaps the column draws between them and the gap below. The column sits at its slot's bottom, so a line it doesn't draw
    /// leaves room above rather than moving the buttons. Without details (the channel list) it is the button row alone.
    static func mobileBlockHeight(_ glass: LiveTVGlassLayout, showsDetails: Bool = true, showsDescription: Bool) -> CGFloat {
        guard showsDetails else { return (buttonSide(glass) + mobileBottomGap).rounded(.up) }
        let line: (CGFloat) -> CGFloat = { glass.ui($0) * 1.22 }
        let title = line(52)
        let meta = glass.ui(6) + max(line(25), glass.ui(30))
        let description = showsDescription ? glass.ui(12) + 2 * line(25) + glass.ui(25) * 0.3 : 0
        return (title + meta + description + glass.ui(26) + buttonSide(glass) + mobileBottomGap).rounded(.up)
    }

    /// Drawn outside the column's frame, so the text keeps its place with or without it.
    private var backing: some View {
        let shade = Self.shade(glass)
        #if os(iOS)
        // Over a moving picture a live blur filter is redrawn by the compositor every video frame. The shade never changes, so it
        // is blurred once into a bitmap (with room for the blur's spread) that the picture just moves under.
        let spread = shade.blur * 3
        return RoundedRectangle(cornerRadius: shade.cornerRadius, style: .continuous)
            .fill(Color.black.opacity(Shade.opacity))
            .padding(.vertical, -shade.vertical)
            .padding(.horizontal, -shade.horizontal)
            .padding(spread)
            .blur(radius: shade.blur)
            .drawingGroup()
            .padding(-spread)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        #else
        return RoundedRectangle(cornerRadius: shade.cornerRadius, style: .continuous)
            .fill(Color.black.opacity(Shade.opacity))
            .padding(.vertical, -shade.vertical)
            .padding(.horizontal, -shade.horizontal)
            .blur(radius: shade.blur)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        #endif
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            details
                #if os(iOS)
                // Flattened with its shadow into one bitmap, redrawn only when the text changes: a shadow drawn live over the
                // picture is an offscreen pass every video frame.
                .padding(glass.ui(20))
                .shadow(color: .black.opacity(0.45), radius: glass.ui(10), y: 1)
                .drawingGroup()
                .padding(-glass.ui(20))
                #endif
            buttons
                .padding(.top, inputs.hidesDetails ? 0 : glass.ui(26))
        }
        .foregroundStyle(.white)
        #if os(tvOS)
        .shadow(color: .black.opacity(0.45), radius: glass.ui(10), y: 1)
        #endif
        .accessibilityElement(children: .contain)
    }

    /// Title, meta line and description. On iOS only these cast the column's shadow: a shadow round the buttons would draw their
    /// live glass offscreen on every update.
    @ViewBuilder
    private var details: some View {
        if inputs.hidesDetails {
            // The channel list: the focused card already shows the channel, and there is no programme to describe.
        } else if let program {
            Text(verbatim: program.title)
                .font(.system(size: glass.ui(52), weight: .bold))
                .tracking(-0.022 * glass.ui(52))
                .lineLimit(1)
            metaLine(for: program)
            if inputs.showsDescription, let description = Self.description(of: program) {
                // Two lines (`.adesc`). The hero's height is fixed, so the text must not give its lines up to fit.
                Text(verbatim: description)
                    .font(.system(size: glass.ui(25)))
                    .lineSpacing(glass.ui(25) * 0.3)
                    .foregroundStyle(.white.opacity(PrototypePlayingGlass.heroDescriptionOpacity))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, glass.ui(12))
            }
        } else if let channel {
            // Mockup `appleHero` without a programme: only the line saying so, then the buttons. The channel's name and labels
            // are the guide row's (no title, no tags here).
            Text(channel.eventSlot?.isIdle == true ? "No event" : "No guide information")
                .font(.system(size: glass.ui(25)))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .opacity(inputs.awaitsListings && channel.eventSlot?.isIdle != true ? 0 : 1)
        }
    }

    /// Mockup `appleHero`: one line holding the time (only when the programme is not on now), the episode, then the
    /// programme's labels (category, language, resolution). Nothing on it leaves an empty line out.
    @ViewBuilder
    private func metaLine(for program: LiveTVPrototypeProgram) -> some View {
        let words = Self.metaWords(for: program, now: inputs.now, ended: actions.showsEndedLabel, locale: locale)
        let labels = Self.programmeLabels(for: program, channel: channel)
        let hasReminder = inputs.hasReminder && program.start > inputs.now
        if words != nil || labels.category != nil || !labels.badges.isEmpty || hasReminder {
            HStack(spacing: glass.ui(12)) {
                if let words {
                    Text(verbatim: words)
                        .font(.system(size: glass.ui(25)))
                        .foregroundStyle(.white.opacity(PrototypePlayingGlass.heroMetaOpacity))
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                // The category reads as words, as a title's genres do on the detail pages; only the feed's facts are badges.
                if let category = labels.category {
                    Text(verbatim: category)
                        .font(.system(size: glass.ui(25)))
                        .foregroundStyle(.white.opacity(PrototypePlayingGlass.heroMetaOpacity))
                        .lineLimit(1)
                }
                if !labels.badges.isEmpty {
                    LiveTVGlassTagRow(texts: labels.badges, languages: labels.languages, size: .hero, glass: glass)
                }
                if hasReminder {
                    // The filled bell alone says it (owner, 24 Nov); the words stay for VoiceOver.
                    Image(systemName: "bell.fill")
                        .font(.system(size: glass.ui(25), weight: .semibold))
                        .fixedSize()
                        .accessibilityLabel(Text("Reminder set"))
                        .accessibilityIdentifier("live-tv-hero-reminder")
                }
            }
            .padding(.top, glass.ui(6))
        }
    }

    /// "8:00 – 8:30 PM · Season 2, Episode 4". On now the time left is in the Watch button, so the line keeps only the
    /// episode; "Ended" comes first once it is over. A 24/7 loop has no times to read: its words are the loop tag.
    static func metaWords(for program: LiveTVPrototypeProgram, now: Date, ended: Bool, locale: Locale) -> String? {
        if program.isContinuousLoop { return LiveTVPrototypeProgram.loopTag }
        let isOnNow = program.start <= now && now < program.end
        let range = isOnNow && !ended ? "" :
            "\(program.start.formatted(.dateTime.hour().minute().locale(locale))) – \(program.end.formatted(.dateTime.hour().minute().locale(locale)))"
        let parts = [ended ? LiveTVDisplayText.resolve("Ended", locale: locale) : "", range, program.subtitle].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The programme's own facts as labels (`progFacts`): its category from the listing, then the feed's language and
    /// resolution. The channel's country is the guide row's, not the programme's.
    /// The programme's category (words) and its feed's badges: language and resolution, never the country (the channel row's).
    static func programmeLabels(
        for program: LiveTVPrototypeProgram, channel: LiveTVPrototypeChannel?
    ) -> (category: String?, badges: [String], languages: Set<String>) {
        let category = program.details?.categories.lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        guard let channel else { return (category, [], []) }
        let tags = channel.tags.filter { if case .country = $0 { false } else { true } }
        return (category, IPTVChannelTag.displayTexts(for: tags, measured: channel.measuredResolution()),
                Set(tags.compactMap(\.language)))
    }

    /// The synopsis alone: the episode is already on the meta line.
    static func description(of program: LiveTVPrototypeProgram) -> String? {
        guard let text = program.details?.description?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    private var actions: LiveTVHeroActions {
        LiveTVHeroActions(program: program, isPlayingChannel: inputs.isPlaying, now: inputs.now)
    }

    /// The menu row's stops that can take focus now: the same set the views below draw.
    private var menuItems: [LiveTVMenuRowItem] {
        LiveTVMenuRowNavigation.items(
            hasChannel: channel != nil,
            showsMultiview: actions.showsMultiview && inputs.multiview != nil,
            primary: actions.primary,
            watchIsEnabled: channel?.eventSlot?.isIdle != true,
            showsSearch: inputs.openSearch != nil)
    }

    /// The row's width taken by the Smart Guide button at its widest (focused: icon, name, chevron), so it can open out to the right
    /// without the host being resized and without moving its neighbours.
    private var smartGuideReservedWidth: CGFloat {
        PrototypeGlassSmartGuideButton.expandedWidth(title: inputs.headingTitle, glass: glass)
    }

    /// The menu row: Watch, Multiview, Favourite, Info, Search, then the Smart Guide button (last: it grows into the free space).
    private var buttons: some View {
        PrototypeGuideMenuRowFocus(
            content: HStack(spacing: glass.ui(16)) {
                if channel != nil {
                    if actions.primary != .none {
                        watchButton(now: inputs.now).menuRowFocus(.watch, inputs.navigation)
                    }
                    if menuItems.contains(.multiview), let multiview = inputs.multiview {
                        PrototypeGlassIconButton(
                            symbol: "rectangle.split.2x2", label: "Add to Multiview", glass: glass, action: multiview)
                            .accessibilityIdentifier(LiveTVMenuRowItem.multiview.accessibilityIdentifier)
                            .menuRowFocus(.multiview, inputs.navigation)
                    }
                    PrototypeGlassIconButton(
                        symbol: inputs.isFavorite ? "star.fill" : "star",
                        label: inputs.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                        glass: glass, action: inputs.toggleFavorite)
                        .accessibilityIdentifier(LiveTVMenuRowItem.favourite.accessibilityIdentifier)
                        .menuRowFocus(.favourite, inputs.navigation)
                    PrototypeGlassIconButton(
                        symbol: "info.circle", label: "Channel Details", glass: glass, action: inputs.info)
                        .accessibilityIdentifier(LiveTVMenuRowItem.info.accessibilityIdentifier)
                        .menuRowFocus(.info, inputs.navigation)
                }
                if let openSearch = inputs.openSearch {
                    PrototypeGlassIconButton(symbol: "magnifyingglass", label: "Search", glass: glass, action: openSearch)
                        .accessibilityIdentifier(LiveTVMenuRowItem.search.accessibilityIdentifier)
                        .menuRowFocus(.search, inputs.navigation)
                }
                if inputs.showsSmartGuide {
                    PrototypeGlassSmartGuideButton(
                        title: inputs.headingTitle, isFiltered: inputs.isFiltered, glass: glass, action: inputs.openHeading)
                        .opacity(inputs.isHeadingOpen ? 0 : 1)
                        .frame(width: smartGuideReservedWidth, alignment: .leading)
                        .menuRowFocus(.smartGuide, inputs.navigation)
                }
            },
            navigation: inputs.navigation, items: menuItems)
        .modifier(PrototypeGlassHeadingFocusPreference(scope: inputs.focusScope, prefers: inputs.prefersFocus))
        // The host sizes to its row, wider than the text column once the Smart Guide button has room to open.
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: Self.buttonSide(glass))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { host in
            // The button is the row's last stop, in the reserved width at its trailing end.
            inputs.reportSmartGuideFrame?(CGRect(
                x: host.maxX - smartGuideReservedWidth, y: host.minY, width: smartGuideReservedWidth, height: host.height))
        }
    }

    private func watchButton(now: Date) -> some View {
        let title = watchTitle == nil ? LiveTVWatchTitle.resolve(primary: actions.primary) : nil
        let isOnNow = program.map { $0.start <= now && now < $0.end } ?? false
        let left = title?.showsTimeLeft == true && isOnNow && program?.isContinuousLoop != true ? program.flatMap {
            LiveTVGlassFormatting.leftShort(remaining: $0.end.timeIntervalSince(now))
        } : nil
        return Button(action: watch) {
            HStack(spacing: glass.ui(10)) {
                Image(systemName: watchTitle == nil ? "play.fill" : "rectangle.split.2x2")
                    .font(.system(size: glass.ui(24), weight: .semibold))
                if let watchTitle {
                    Text(watchTitle)
                } else if let title {
                    Self.text(for: title)
                    if let left {
                        Text(left).opacity(Self.buttonSecondaryOpacity)
                    }
                }
            }
            .font(.system(size: glass.ui(Self.buttonFontSize), weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, glass.ui(28))
            .frame(minWidth: Self.buttonSide(glass), minHeight: Self.buttonSide(glass))
        }
        // A new channel's words replace the old at once: inside a channel switch's animation they cross-fade and the glass capsule
        // morphs to the new width, which leaves a ghost of the old label behind the new one when channels change quickly.
        .transaction(value: "\(watchTitle ?? "")|\(String(describing: title))|\(left ?? "")") { $0.animation = nil }
        .disabled(channel?.eventSlot?.isIdle == true)
        .buttonStyle(PrototypeGlassHeroButtonStyle(isPrimary: Self.watchIsSolidAtRest))
        .accessibilityLabel(watchTitle.map { Text($0) } ?? title.map { Self.text(for: $0) } ?? Text("Watch"))
        .accessibilityIdentifier(LiveTVMenuRowItem.watch.accessibilityIdentifier)
    }

    private static func text(for title: LiveTVWatchTitle) -> Text {
        switch title {
        case .watch: Text("Watch")
        case .resume: Text("Resume")
        case .watchLive: Text("Watch Live")
        }
    }
}

/// One 60 pt control. Glass at rest; focus turns it into a white capsule with black ink. Watch, Multiview, Favourite and Info
/// are all this one style.
struct PrototypeGlassHeroButtonStyle: ButtonStyle {
    /// Drawn as the white capsule without focus: touch's Watch, the row's primary action (tvOS shows it by focusing Watch).
    var isPrimary = false
    @Environment(\.isFocused) private var focused
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    private var isFocused: Bool { focused || isPrimary }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background { PrototypeGlassPillBackground(isSolid: isFocused, reduceTransparency: reduceTransparency) }
            .scaleEffect(focused ? 1.07 : (configuration.isPressed ? 0.97 : 1))
            .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}

private struct PrototypeGlassPillBackground: View {
    let isSolid: Bool
    let reduceTransparency: Bool

    @ViewBuilder var body: some View {
        if isSolid {
            Capsule().fill(Color.white)
        } else if reduceTransparency {
            Capsule().fill(Color.white.opacity(0.22))
        } else if #available(iOS 26.0, tvOS 26.0, *) {
            Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
        } else {
            Capsule().fill(.ultraThinMaterial)
        }
    }
}

/// Takes its layout tokens as a value: it is drawn inside the menu row's focus host, which does not carry the environment.
private struct PrototypeGlassIconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let glass: LiveTVGlassLayout
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: glass.ui(26), weight: .semibold))
                .frame(width: PrototypeGlassHero.buttonSide(glass), height: PrototypeGlassHero.buttonSide(glass))
        }
        .buttonStyle(PrototypeGlassHeroButtonStyle())
        .accessibilityLabel(Text(label))
    }
}

/// The guide's heading metrics: the Smart Guide's name sits at the start of the guide's time row inside its glass (the first time
/// label is left out there: the window's start is implied). Its own size values are kept for the placement of what sits around it.
enum PrototypeGlassHeading {
    /// The name (1080p `ui` sizes), as the quick menu measured it.
    static let fontSize: CGFloat = 30
    /// The count after a name: smaller, and dim.
    static let countFontSize: CGFloat = 22
    static let countGap: CGFloat = 6
    /// Watch's height: the time row is centred on it.
    static let height = PrototypeGlassHero.buttonHeight
    static let chevronGap: CGFloat = 8
    static let chevronSize: CGFloat = 20
    /// The padding either side of the name, so it stays on the plate numbers' line.
    static let horizontalPadding: CGFloat = 22
    /// The time row's centre on screen.
    static func centerY(_ glass: LiveTVGlassLayout) -> CGFloat { glass.guideTop + glass.rulerHeight / 2 }

    /// The caption's type (mockup `.sgname`).
    static let captionFontSize: CGFloat = 21
    /// The caption's leading edge on screen: the plate numbers' line.
    static func captionX(_ glass: LiveTVGlassLayout) -> CGFloat { glass.headingLeadingX + glass.ui(horizontalPadding) }
    private static func timelineX(_ glass: LiveTVGlassLayout) -> CGFloat { glass.leadingInset + glass.plateWidth + glass.cellGap }
    /// Where the first and second times (5:00, 5:30) start on screen.
    static func firstTimeX(_ glass: LiveTVGlassLayout) -> CGFloat { timelineX(glass) + PrototypeLayout.rulerLabelInset }
    static func secondTimeX(_ glass: LiveTVGlassLayout, canvasWidth: CGFloat = 1_920) -> CGFloat {
        let x = timelineX(glass)
        return x + (canvasWidth - glass.trailingInset - x) * 1_800 / glass.windowSeconds + PrototypeLayout.rulerLabelInset
    }
    private static func captionGap(_ glass: LiveTVGlassLayout) -> CGFloat { glass.ui(PrototypeGuideCellMetrics.rulerLabelGap) }

    /// The first time shows when the whole Smart Guide name ends a gap before it; otherwise the name takes its place.
    static func captionLeavesFirstTime(_ title: String, glass: LiveTVGlassLayout) -> Bool {
        let width = LiveTVGlassTextMeasure.width(title, size: glass.ui(captionFontSize), weight: .semibold)
        return captionX(glass) + width + captionGap(glass) <= firstTimeX(glass)
    }

    /// The caption's room: up to a gap before the second time. Only a name longer than that ends in "...".
    static func captionMaxWidth(_ glass: LiveTVGlassLayout) -> CGFloat {
        max(0, secondTimeX(glass) - captionGap(glass) - captionX(glass))
    }
}

/// The Smart Guide's name on the guide's time row (mockup `.sgname`): 21 pt semibold, white 60%. It shares the row with the first
/// time (shown only when the whole name fits before it) and ends in "..." only where it would reach the second time. Quiet: it takes no focus and VoiceOver reads the Smart Guide button instead.
private struct PrototypeGlassSmartGuideCaption: View {
    let title: String
    @Environment(\.liveTVGlassLayout) private var glass

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: glass.ui(PrototypeGlassHeading.captionFontSize), weight: .semibold))
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: PrototypeGlassHeading.captionMaxWidth(glass), alignment: .leading)
            .frame(height: glass.ui(PrototypeGlassHeading.height))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The Smart Guide button (mockup `.btn.gb`). At rest the round glass icon button of Favourite and Info; "switched on" (a Smart Guide
/// is in effect) it takes a lighter fill and a white ring. Focused it opens out to its right into a capsule: icon, the Smart Guide's
/// name and a chevron, growing from its leading edge (no animation with Reduce Motion).
struct PrototypeGlassSmartGuideButton: View {
    let title: String
    let isFiltered: Bool
    let glass: LiveTVGlassLayout
    let action: () -> Void

    private static let nameFontSize: CGFloat = 24
    private static let nameMaxWidth: CGFloat = 420
    private static let iconSize: CGFloat = 26
    private static let chevronSize: CGFloat = 20
    private static let leadingPadding: CGFloat = 16
    private static let trailingPadding: CGFloat = 18
    private static let gap: CGFloat = 10

    /// The name's width in the focused capsule: all of it, up to 420 pt (only a longer name ends in "...").
    static func nameWidth(title: String, glass: LiveTVGlassLayout) -> CGFloat {
        min(LiveTVGlassTextMeasure.width(title, size: glass.ui(nameFontSize), weight: .semibold) + 1, glass.ui(nameMaxWidth))
    }

    /// A symbol's drawn width at its font size and weight (wider than its point size for these two).
    private static func symbolWidth(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight) -> CGFloat {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))?.size.width ?? size
    }

    /// The focused capsule's width for `title`: the room the row keeps free to the button's right.
    static func expandedWidth(title: String, glass: LiveTVGlassLayout) -> CGFloat {
        let icon = symbolWidth("line.3.horizontal.decrease", size: glass.ui(iconSize), weight: .semibold)
        let chevron = symbolWidth("chevron.down", size: glass.ui(chevronSize), weight: .heavy)
        let fixed = glass.ui(leadingPadding + gap + gap + trailingPadding) + icon + chevron
        // The focused 7% scale is drawn from the leading edge into the free space; it takes no layout room.
        return max(glass.ui(PrototypeGlassHero.buttonHeight), (fixed + nameWidth(title: title, glass: glass)).rounded(.up))
    }

    var body: some View {
        Button(action: action) {
            Content(title: title, glass: glass)
        }
        .buttonStyle(PrototypeGlassSmartGuideStyle(isFiltered: isFiltered))
        // Its own size, never squeezed by the row: the reserved width beside it is room, not a limit.
        .fixedSize()
        .accessibilityLabel(Text("Smart Guide, \(title)"))
        .accessibilityIdentifier(LiveTVMenuRowItem.smartGuide.accessibilityIdentifier)
    }

    private struct Content: View {
        let title: String
        let glass: LiveTVGlassLayout
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            HStack(spacing: glass.ui(PrototypeGlassSmartGuideButton.gap)) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: glass.ui(PrototypeGlassSmartGuideButton.iconSize), weight: .semibold))
                if isFocused {
                    Text(verbatim: title)
                        .font(.system(size: glass.ui(PrototypeGlassSmartGuideButton.nameFontSize), weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: PrototypeGlassSmartGuideButton.nameWidth(title: title, glass: glass), alignment: .leading)
                        .transition(reduceMotion ? .identity : .opacity)
                    Image(systemName: "chevron.down")
                        .font(.system(size: glass.ui(PrototypeGlassSmartGuideButton.chevronSize), weight: .heavy))
                        .opacity(0.5)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .padding(.leading, isFocused ? glass.ui(PrototypeGlassSmartGuideButton.leadingPadding) : 0)
            .padding(.trailing, isFocused ? glass.ui(PrototypeGlassSmartGuideButton.trailingPadding) : 0)
            .frame(minWidth: glass.ui(PrototypeGlassHero.buttonHeight), minHeight: glass.ui(PrototypeGlassHero.buttonHeight))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFocused)
        }
    }
}

private struct PrototypeGlassSmartGuideStyle: ButtonStyle {
    let isFiltered: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background {
                if isFiltered && !isFocused {
                    // "Switched on": a lighter fill and a 2 pt inset white ring. No dot or badge.
                    Capsule().fill(Color.white.opacity(0.24))
                        .overlay { Capsule().strokeBorder(Color.white.opacity(0.9), lineWidth: 2) }
                } else {
                    PrototypeGlassPillBackground(isSolid: isFocused, reduceTransparency: reduceTransparency)
                }
            }
            // Grows from its leading edge, into the free space on its right.
            .scaleEffect(isFocused ? 1.07 : (configuration.isPressed ? 0.97 : 1), anchor: .leading)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isFocused)
    }
}

/// What the menu row needs from the screen: where focus is, and the routes out of the row.
struct PrototypeGuideMenuRowNavigation {
    /// The row's focused stop (nil while focus is elsewhere).
    let focus: FocusState<LiveTVMenuRowItem?>.Binding
    /// Left from the heading (R1); nil when there is no sidebar.
    let openSidebar: (() -> Void)?
    /// Down and Back leave the row for the guide (R4, R6).
    let requestPlate: (PrototypeGuidePlateRequest) -> Void
}

extension View {
    @ViewBuilder fileprivate func menuRowFocus(
        _ item: LiveTVMenuRowItem, _ navigation: PrototypeGuideMenuRowNavigation?
    ) -> some View {
        if let navigation { focused(navigation.focus, equals: item) } else { self }
    }
}

/// Hosts a part of the menu row in the focus host that routes its presses (see `LiveTVMenuRowNavigation`), and makes Back
/// there open the rail (R6), or return to the guide where there is none. Without navigation the content is drawn as it is.
struct PrototypeGuideMenuRowFocus<Content: View>: View {
    let content: Content
    let navigation: PrototypeGuideMenuRowNavigation?
    let items: [LiveTVMenuRowItem]

    @ViewBuilder var body: some View {
        #if os(tvOS)
        if let navigation {
            PrototypeGuideMenuRowFocusHost(
                content: content.onExitCommand {
                    // The press is spent here; the shell's own Back (the sidebar) ignores it.
                    TVBackConsumption.closePanel("menuRow") {
                        if let openSidebar = navigation.openSidebar { openSidebar() } else { navigation.requestPlate(.lastFocusedItem) }
                    }
                },
                navigation: navigation,
                route: LiveTVMenuRowNavigation(items: items, canOpenSidebar: navigation.openSidebar != nil))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(tvOS)

/// Scope directional vetoes to the menu row alone. SwiftUI's move command can
/// be bypassed when UIKit already has a spatial target (notably on Down).
private struct PrototypeGuideMenuRowFocusHost<Content: View>: UIViewControllerRepresentable {
    let content: Content
    let navigation: PrototypeGuideMenuRowNavigation
    let route: LiveTVMenuRowNavigation

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller(rootView: AnyView(EmptyView()))
        controller.safeAreaRegions = []
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        let environment = context.environment
        controller.navigation = environment.isEnabled && !environment.accessibilityVoiceOverEnabled ? navigation : nil
        controller.route = route
        controller.isRTL = environment.layoutDirection == .rightToLeft
        controller.rootView = AnyView(content
            .environment(\.isEnabled, environment.isEnabled)
            .environment(\.layoutDirection, environment.layoutDirection)
            .environment(\.colorScheme, environment.colorScheme)
            .environment(\.locale, environment.locale)
            .environment(\.liveTVGlassLayout, environment.liveTVGlassLayout)
            .environment(\.plozzReduceTransparency, environment.plozzReduceTransparency))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context) -> CGSize? {
        uiViewController.sizeThatFits(in: proposal.replacingUnspecifiedDimensions(by: .init(width: 1_920, height: 1_080)))
    }

    final class Controller: UIHostingController<AnyView>, HorizontalNavigationInputOwning {
        var navigation: PrototypeGuideMenuRowNavigation?
        var route = LiveTVMenuRowNavigation(items: [], canOpenSidebar: false)
        var isRTL = false
        /// The row routes Left and Right itself (including the sidebar), so the shell's edge fallback stays out of it.
        var ownsHorizontalNavigationInput: Bool { navigation != nil }
        private var pendingMove = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            NotificationCenter.default.addObserver(
                self, selector: #selector(focusMovementFailed(_:)),
                name: UIFocusSystem.movementDidFailNotification, object: nil
            )
        }

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            !redirect(context) && super.shouldUpdateFocus(in: context)
        }

        @objc private func focusMovementFailed(_ notification: Notification) {
            guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                    as? UIFocusUpdateContext else { return }
            _ = redirect(context)
        }

        private func direction(of heading: UIFocusHeading) -> LiveTVMenuRowNavigation.Direction? {
            let leading: UIFocusHeading = isRTL ? .right : .left
            let trailing: UIFocusHeading = isRTL ? .left : .right
            switch heading {
            case leading: return .leading
            case trailing: return .trailing
            case .up: return .up
            case .down: return .down
            default: return nil
            }
        }

        /// True when the press is the row's: the engine's own move is vetoed, and the routed one (if any) is made once the
        /// veto has returned, if focus is still where the press began.
        private func redirect(_ context: UIFocusUpdateContext) -> Bool {
            guard let navigation, let previous = context.previouslyFocusedItem,
                  NativeFocusRegion.contains(previous, in: view),
                  let direction = direction(of: context.focusHeading),
                  let item = navigation.focus.wrappedValue,
                  let epoch = DetailTransitionNavigation.navigationInputEpoch(in: view) else { return false }
            let action: () -> Void
            switch route.move(from: item, direction) {
            case .native: return false
            // Up, and Right on the last stop: the press is spent and focus stays.
            case .stay: return true
            case let .focus(next): action = { navigation.focus.wrappedValue = next }
            case .openSidebar:
                guard let openSidebar = navigation.openSidebar else { return false }
                action = openSidebar
            case .returnToGuide: action = { navigation.requestPlate(.lastFocusedItem) }
            }
            guard !pendingMove else { return true }
            pendingMove = true
            DispatchQueue.main.async { [weak self, weak previous] in
                guard let self else { return }
                pendingMove = false
                guard navigation.focus.wrappedValue == item, self.navigation != nil, let previous,
                      UIFocusSystem.focusSystem(for: view)?.focusedItem === previous,
                      DetailTransitionNavigation.navigationInputEpoch(in: view) == epoch else { return }
                action()
            }
            return true
        }
    }
}

#endif

struct PrototypeGlassHeadingFocusPreference: ViewModifier {
    let scope: Namespace.ID?
    let prefers: Bool

    @ViewBuilder func body(content: Content) -> some View {
        #if os(tvOS)
        if let scope { content.prefersDefaultFocus(prefers, in: scope) } else { content }
        #else
        content
        #endif
    }
}

extension PrototypePreviewLayout {
    /// Screen x of the heading capsule's edge: the name lines up with the plate numbers (130 at 1080p).
    var glassHeadingScreenX: CGFloat { glass.headingLeadingX }
    /// The hero's right edge, inset from the screen edge like the guide's.
    var glassHeroScreenMaxXInset: CGFloat { glass.trailingInset }

    /// Padding that puts the heading capsule at `glassHeadingScreenX` on screen;
    /// negative when the content frame starts to its right.
    var glassHeadingLeadingInset: CGFloat {
        glassHeadingScreenX - (contentFrame.minX - bounds.minX)
    }

    /// Padding that pulls the hero column's right edge in to `glassHeroScreenMaxXInset` from the screen edge.
    var glassHeroTrailingInset: CGFloat {
        max(0, contentFrame.maxX - (bounds.maxX - glassHeroScreenMaxXInset))
    }
}
#endif
