import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

/// How a guide cell reads against the clock. Drives the cell's fill and ink.
enum PrototypeGuideTone: Equatable {
    case upcoming, onNow, ended, noData

    init(program: LiveTVPrototypeProgram?, now: Date) {
        guard let program else {
            self = .noData
            return
        }
        if program.end <= now { self = .ended }
        else if program.start <= now { self = .onNow }
        else { self = .upcoming }
    }

    /// White opacity of the resting cell fill.
    var fillOpacity: Double {
        switch self {
        case .upcoming, .onNow: 0.065
        case .ended, .noData: 0.035
        }
    }

    /// White opacity of the title. Focus does not change it.
    var inkOpacity: Double {
        switch self {
        case .upcoming: 1
        case .onNow: 0.8
        case .ended: 0.55
        case .noData: 0.5
        }
    }
}

/// Pure geometry for a guide cell and its ruler, shared by the views and tests.
enum PrototypeGuideCellMetrics {
    /// A cell narrower than this shows no title.
    static let minimumTitleWidth: CGFloat = 110
    /// Wider cells grow less on focus.
    static let wideCellWidth: CGFloat = 600

    static func showsTitle(cellWidth: CGFloat) -> Bool {
        cellWidth >= minimumTitleWidth
    }

    static func focusScale(cellWidth: CGFloat) -> CGFloat {
        cellWidth > wideCellWidth ? 1.02 : 1.04
    }

    /// Width of the progress fill, drawn inside the cell before it scales about
    /// its centre, so the fill's right edge lands on screen where "now" is:
    /// `elapsed` points from the cell's leading edge, whatever the focus scale.
    static func elapsedFillWidth(elapsed: CGFloat, cellWidth: CGFloat, scale: CGFloat) -> CGFloat {
        guard elapsed > 0, cellWidth > 0, scale > 0 else { return 0 }
        let reached = min(elapsed, cellWidth)
        return max(0, cellWidth / 2 + (reached - cellWidth / 2) / scale)
    }

    /// A half-hour ruler label whose slot has finished.
    static func isGone(tickStart: Date, now: Date) -> Bool {
        tickStart.addingTimeInterval(1_800) <= now
    }
}

#if os(tvOS)
/// The one piece of glass that moves with guide focus: a focused cell or plate.
struct PrototypeGuideFocusGlass: View {
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(tvOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: shape)
                .overlay { shape.fill(.white.opacity(0.10)) }
        } else {
            shape.fill(.white.opacity(0.17))
        }
    }
}

/// The soft drop shadow under a focused cell, drawn outside the cell only so it
/// cannot haze the glass.
private struct PrototypeGuideFocusShadow: View {
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(.black)
            .shadow(color: .black.opacity(0.6), radius: 24, y: 22)
            .mask {
                Rectangle().overlay { shape.blendMode(.destinationOut) }
                    .compositingGroup()
            }
            .padding(-1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Programme cell: a flat tinted fill at rest, glass with a progress fill when
/// focused. The title colour comes from `PrototypeGuideCellTitle`.
struct PrototypeGuideCellStyle: ButtonStyle {
    let tone: PrototypeGuideTone
    let cellWidth: CGFloat
    /// Points from the cell's leading edge to "now" (≤ 0 when not on now).
    let elapsedWidth: CGFloat
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PrototypeGuideCellBody(
            configuration: configuration, tone: tone, cellWidth: cellWidth,
            elapsedWidth: elapsedWidth, focusChanged: focusChanged)
    }
}

private struct PrototypeGuideCellBody: View {
    let configuration: ButtonStyle.Configuration
    let tone: PrototypeGuideTone
    let cellWidth: CGFloat
    let elapsedWidth: CGFloat
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var solidFocus: Bool { focused && (reduceTransparency || contrast == .increased) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrototypeLayout.programRadius, style: .continuous)
        let scale = PrototypeGuideCellMetrics.focusScale(cellWidth: cellWidth)
        configuration.label
            .environment(\.prototypeGuideSolidFocus, solidFocus)
            .background {
                ZStack {
                    if focused {
                        if solidFocus { shape.fill(palette.accent) }
                        else { PrototypeGuideFocusGlass(cornerRadius: PrototypeLayout.programRadius) }
                    } else {
                        shape.fill(.white.opacity(tone.fillOpacity))
                    }
                    if focused, !solidFocus, tone == .onNow {
                        Rectangle()
                            .fill(.white.opacity(0.09))
                            .frame(width: PrototypeGuideCellMetrics.elapsedFillWidth(
                                elapsed: elapsedWidth, cellWidth: cellWidth, scale: scale))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .clipShape(shape)
                    }
                }
                .background {
                    if focused { PrototypeGuideFocusShadow(cornerRadius: PrototypeLayout.programRadius) }
                }
            }
            .scaleEffect(focused ? scale : 1)
            .zIndex(focused ? 1 : 0)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in focusChanged?(value) }
    }
}

/// Channel plate: transparent at rest, the same glass as a cell when focused;
/// it lightens and never scales.
struct PrototypeGuidePlateStyle: ButtonStyle {
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PrototypeGuidePlateBody(configuration: configuration, focusChanged: focusChanged)
    }
}

private struct PrototypeGuidePlateBody: View {
    let configuration: ButtonStyle.Configuration
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrototypeLayout.rowRadius, style: .continuous)
        configuration.label
            .background {
                if focused {
                    if reduceTransparency || contrast == .increased {
                        shape.fill(palette.fill)
                    } else {
                        PrototypeGuideFocusGlass(cornerRadius: PrototypeLayout.rowRadius)
                    }
                }
            }
            .opacity(configuration.isPressed ? 0.85 : 1)
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in focusChanged?(value) }
    }
}

private struct PrototypeGuideSolidFocusKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The focused cell sits on a solid accent fill, so its title takes the on-accent ink.
    fileprivate var prototypeGuideSolidFocus: Bool {
        get { self[PrototypeGuideSolidFocusKey.self] }
        set { self[PrototypeGuideSolidFocusKey.self] = newValue }
    }
}

/// A programme cell's title: 27 pt, medium (semibold when focused), toned by the clock.
struct PrototypeGuideCellTitle: View {
    let program: LiveTVPrototypeProgram
    let now: Date
    let cellWidth: CGFloat
    @Environment(\.isFocused) private var focused
    @Environment(\.prototypeGuideSolidFocus) private var solidFocus
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = PrototypeLayout.guideFontSize

    var body: some View {
        let tone = PrototypeGuideTone(program: program, now: now)
        Group {
            if PrototypeGuideCellMetrics.showsTitle(cellWidth: cellWidth) {
                Text(program.title)
                    .font(.system(size: fontSize, weight: focused ? .semibold : .medium))
                    .foregroundStyle(solidFocus ? palette.onAccent : Color.white.opacity(tone.inkOpacity))
                    .lineLimit(1)
            } else {
                Color.clear
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(program.title))
        .accessibilityValue(
            Text("\(program.start, format: .dateTime.hour().minute()) to \(program.end, format: .dateTime.hour().minute())")
        )
    }
}

/// The channel plate: number, then the provider logo (or the name when there is none).
struct PrototypeGuidePlateContent: View {
    let channel: LiveTVPrototypeChannel
    let size: CGSize
    @Environment(\.isFocused) private var focused

    private var scale: CGFloat { size.height / 82 }

    var body: some View {
        HStack(spacing: 0) {
            Text(channel.number, format: .number.grouping(.never))
                .font(.system(size: 25 * scale, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(focused ? 0.62 : 0.40))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .offset(y: -0.7 * scale)
                .frame(width: PrototypeLayout.plateNumberWidth * scale, alignment: .leading)
            logoZone
        }
        .padding(.leading, PrototypeLayout.plateLeadingInset * scale)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The channel's name as the mark, per the mockup's `.lfb`: 19 pt semibold, 1.14 line height, centred, two lines,
    /// 88% white. The text gives up the 4K word's room (2.5 badge font sizes); the word hangs at its top-right corner.
    /// A long word shrinks (down to 70%) rather than breaking mid-word; "/" offers a break point.
    private func nameMark(width: CGFloat) -> some View {
        let badge = IPTVChannelTag.ultraHighDefinitionBadge(in: channel.tags)?.badgeText
        let badgeFont = Self.badgeFontSize * scale
        return Text(Self.breakableName(channel.name))
            .font(.system(size: 19 * scale, weight: .semibold))
            .foregroundStyle(.white.opacity(0.88))
            .multilineTextAlignment(.center)
            .lineSpacing(-1 * scale)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: Self.nameMaxWidth(zoneWidth: width, hasBadge: badge != nil, badgeRoom: (badgeFont * 2.5).rounded()))
            .fixedSize(horizontal: true, vertical: false)
            .overlay(alignment: .topTrailing) {
                if let badge {
                    QualityBadge(text: badge, fontSize: badgeFont)
                        .alignmentGuide(.trailing) { $0[.leading] }
                        .offset(y: -badgeFont * 1.34 * 0.22)
                }
            }
    }

    /// Whether the plate draws the channel's name: the channel has no displayable logo (a provider logo never is).
    static func drawsNameAsMark(_ channel: LiveTVPrototypeChannel) -> Bool {
        channel.displayedLogoURL == nil && channel.source != .plozz
    }

    /// The 4K word's font size in the 1080p reference cell.
    static let badgeFontSize: CGFloat = 18.5

    /// The widest the name may be: the zone, less a few points either side and the 4K word's room when it is drawn.
    static func nameMaxWidth(zoneWidth: CGFloat, hasBadge: Bool, badgeRoom: CGFloat) -> CGFloat {
        max(1, zoneWidth - 8 - (hasBadge ? badgeRoom : 0))
    }

    /// The name with a zero-width break opportunity after each "/", so "A/B" can wrap there instead of mid-word.
    static func breakableName(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "/\u{200B}")
    }

    /// The remaining width, less the trailing inset; the logo is centred in it.
    private var logoZone: some View {
        let zoneWidth = max(
            1, size.width - (PrototypeLayout.plateLeadingInset + PrototypeLayout.plateNumberWidth
                + PrototypeLayout.plateLogoTrailingInset) * scale)
        return Group {
            if Self.drawsNameAsMark(channel) {
                nameMark(width: zoneWidth)
            } else {
                // The logo draws itself in a 252 × 82 reference cell; it is
                // centred in the zone, which sits left of that cell's centre.
                PrototypeStationMark(
                    channel: channel, plateSize: CGSize(width: 252 * scale, height: size.height),
                    cornerRadius: PrototypeLayout.rowRadius, usesBareLogo: true,
                    qualityBadge: IPTVChannelTag.ultraHighDefinitionBadge(in: channel.tags)?.badgeText)
                    .fixedSize()
            }
        }
        .frame(width: zoneWidth, height: size.height)
    }
}
#endif

extension View {
    /// Programme slots clip to the row, except on tvOS where a focused cell grows past it.
    @ViewBuilder
    func programSlotClip() -> some View {
        #if os(tvOS)
        self
        #else
        clipped()
        #endif
    }

    /// The standard guide context menu, unless the presentation owner replaces it.
    @ViewBuilder
    func optionalContextMenu<Menu: View>(
        isAttached: Bool, @ViewBuilder content menu: () -> Menu
    ) -> some View {
        if isAttached { contextMenu { menu() } } else { self }
    }
}

#if os(tvOS)
extension View {
    /// Reports a held Select with the view's screen frame. `consumed` is set so
    /// the release that follows isn't also taken as a tap; it clears on its own
    /// if no release reaches the button.
    @ViewBuilder
    func holdsForPresentation(_ hold: ((CGRect) -> Void)?, consumed: Binding<Bool>) -> some View {
        if let hold {
            modifier(PrototypeGuideHold(hold: hold, consumed: consumed))
        } else {
            self
        }
    }
}

private struct PrototypeGuideHold: ViewModifier {
    /// Held Select, in seconds.
    static let duration = 0.45
    private static let consumedLifetime: Duration = .seconds(1)
    private final class FrameBox { var frame = CGRect.zero }

    let hold: (CGRect) -> Void
    @Binding var consumed: Bool
    @State private var box = FrameBox()

    func body(content: Content) -> some View {
        content
            // Written into a plain box: scrolling must not re-render every cell.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { [box] in box.frame = $0 }
            .simultaneousGesture(LongPressGesture(minimumDuration: Self.duration).onEnded { _ in
                consumed = true
                hold(box.frame)
                Task { @MainActor in
                    try? await Task.sleep(for: Self.consumedLifetime)
                    consumed = false
                }
            })
    }
}
#endif
