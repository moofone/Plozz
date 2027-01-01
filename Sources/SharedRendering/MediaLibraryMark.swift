#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public enum MediaLibraryMark: Equatable, Sendable {
    case notInLibrary
    case requestable
    case requested

    public var systemImage: String {  // l10n:content — SF Symbol name, not copy
        switch self {
        case .notInLibrary: return "binoculars.fill"
        case .requestable: return "plus.circle.fill"
        case .requested: return "clock"
        }
    }

    public var accessibilityLabel: LocalizedStringResource {
        switch self {
        case .notInLibrary:
            return LocalizedStringResource(
                "libraryMark.notInLibrary",
                defaultValue: "Not in your library",
                comment: """
                    Accessibility label for the corner mark on a poster whose title \
                    the viewer does not own. Describes a state, not a command.
                    """
            )
        case .requestable:
            return LocalizedStringResource(
                "libraryMark.requestable",
                defaultValue: "Not in your library — can be requested",
                comment: """
                    Accessibility label for the corner mark on a poster whose title \
                    the viewer does not own but can request through Seerr. Describes \
                    a state; selecting the card opens the title, it does not request it.
                    """
            )
        case .requested:
            return LocalizedStringResource(
                "libraryMark.requested",
                defaultValue: "Not in your library — already requested",
                comment: """
                    Accessibility label for the clock on a poster with an existing \
                    pending or approved Seerr request. It does not mean the title \
                    is playable or that a download has started.
                    """
            )
        }
    }

    public static func mark(for item: MediaItem, seerConnected: Bool) -> MediaLibraryMark? {
        mark(
            isNotInLibrary: TitleClassifier.isNotOwnedForBadge(item),
            availability: item.availability,
            seerConnected: seerConnected
        )
    }

    static func mark(
        isNotInLibrary: Bool,
        availability: MediaAvailabilityStatus?,
        seerConnected: Bool
    ) -> MediaLibraryMark? {
        guard isNotInLibrary else { return nil }
        guard seerConnected else { return .notInLibrary }
        switch availability {
        case .pending, .processing: return .requested
        default: return .requestable
        }
    }
}

public struct MediaLibraryMarkView: View {
    private let mark: MediaLibraryMark
    private let size: CGFloat
    @Environment(\.plozzSearchPosterBadges) private var isSearchBadge

    private static let secondaryLayer = Color(white: 0.5).opacity(0.7)

    public init(mark: MediaLibraryMark, size: CGFloat) {
        self.mark = mark
        self.size = size
    }

    public var body: some View {
        if isSearchBadge {
            searchBadge
        } else {
            posterMark
        }
    }

    /// A plain dark disc, matching the badge baked into native search posters.
    private var searchBadge: some View {
        Circle()
            .fill(Color(white: SearchPosterBadge.discWhite))
            .overlay {
                Image(systemName: SearchPosterBadge.glyph(for: mark))
                    .font(.system(size: SearchPosterBadge.glyphSize(diameter: size), weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel(Text(mark.accessibilityLabel))
    }

    private var posterMark: some View {
        let symbol = Image(systemName: mark.systemImage).resizable().scaledToFit()
        return Group {
            if mark == .requested || mark == .requestable {
                // Both symbols use the same face, including its antialiased rim.
                Circle().fill(Self.secondaryLayer)
                    .overlay {
                        symbol.symbolRenderingMode(.monochrome)
                            .foregroundStyle(.white)
                            .mask { Circle().scaleEffect(0.72) }
                    }
            } else {
                symbol.symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Self.secondaryLayer)
            }
        }
        .frame(width: size, height: size)
        .font(.system(size: size, weight: .semibold))
        .accessibilityLabel(Text(mark.accessibilityLabel))
    }

    public static func size(forCardWidth width: CGFloat) -> CGFloat {
        (width * (MediaWatchIndicatorStyle.badgeSize / MediaWatchIndicatorStyle.posterWidth)).rounded()
    }
}

public extension EnvironmentValues {
    /// Search posters mark what can't be played on a dark disc. Watch state is unchanged.
    @Entry var plozzSearchPosterBadges = false
}

/// The search result badge, shared by the baked bitmap and ``MediaLibraryMarkView``.
public enum SearchPosterBadge {
    /// At the default density.
    public static let standardDiameter: CGFloat = 52

    /// Follows the poster it is on, but stays legible on the smallest.
    public static func diameter(scale: CGFloat) -> CGFloat { max(36, (standardDiameter * scale).rounded()) }
    public static func inset(diameter: CGFloat) -> CGFloat { (diameter * 12 / standardDiameter).rounded() }
    public static func glyphSize(diameter: CGFloat) -> CGFloat { (diameter * 27 / standardDiameter).rounded() }

    public static let discWhite = 0.12

    public static func glyph(for mark: MediaLibraryMark) -> String {  // l10n:content — SF Symbol name, not copy
        mark == .requested ? "clock" : "plus"
    }
}

public extension MediaPlaybackIndicatorState {
    /// A clock once requested, otherwise a plus for anything not in the library, and nothing
    /// for a title that is.
    func searchBadge(hidesStatus: Bool) -> MediaLibraryMark? {
        guard !hidesStatus, MediaPlaybackIndicatorPresentation.showsWatchStatus(for: kind) else { return nil }
        return libraryMark(seerConnected: true)
    }

    /// What VoiceOver says for that badge: without Seerr, a plus is no offer to request.
    func searchBadgeLabel(hidesStatus: Bool, seerConnected: Bool) -> LocalizedStringResource? {
        guard let badge = searchBadge(hidesStatus: hidesStatus) else { return nil }
        return (badge == .requestable && !seerConnected ? MediaLibraryMark.notInLibrary : badge).accessibilityLabel
    }
}
#endif
