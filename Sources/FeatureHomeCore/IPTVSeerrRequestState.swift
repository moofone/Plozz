import CoreModels
import Foundation

/// Gating and status mapping for the round "Request a better version" hero button shown
/// on an IPTV movie or episode.
///
/// IPTV VOD is often low quality; the button asks Seerr to get a proper copy
/// (Radarr/Sonarr download it outside Plozz) while Play keeps streaming the IPTV
/// copy. The view stays thin: it only renders what this type decides.
public enum IPTVSeerrRequestState {
    /// What the button looks like. A missing presentation hides the button.
    public enum Presentation: Equatable, Sendable {
        /// Not tracked by Seerr — actionable.
        case request
        /// Awaiting approval, searching, or awaiting release — focusable, inert.
        case requested(awaitingRelease: Bool)
        /// Actively downloading — focusable, inert, shows a progress ring.
        case downloading(progress: Double)

        public var isActionable: Bool { self == .request }

        /// The shared request-status presentation, for the badge glyph and label.
        public var heroCTA: HeroCTA {
            switch self {
            case .request: .request
            case .requested(let awaitingRelease): awaitingRelease ? .awaitingRelease : .requested
            case .downloading(let progress): .downloading(progress: progress)
            }
        }
    }

    /// Whether the item kind and provider can show the button at all. The
    /// provider kind is the active source's (`.iptv`); live channels are never
    /// movies or episodes.
    public static func isEligible(kind: MediaItemKind, providerKind: ProviderKind?) -> Bool {
        providerKind == .iptv && (kind == .movie || kind == .episode)
    }

    /// Whether the parent series must be loaded to resolve the Seerr subject.
    public static func needsParentSeries(
        for item: MediaItem, providerKind: ProviderKind?, seerConnected: Bool,
        allowsDiscovery: Bool = true
    ) -> Bool {
        allowsDiscovery && seerConnected && item.kind == .episode
            && isEligible(kind: .episode, providerKind: providerKind)
            && (item.seasonNumber ?? 0) > 0
            && item.seriesID?.isEmpty == false
    }

    /// The item Seerr is asked about: the movie itself, or an episode's series
    /// (an episode's own TMDB id identifies the episode, never the show). Also
    /// accepts an IPTV series page directly. `nil` hides the button, including
    /// when the active profile's discovery policy denies Seerr (`allowsDiscovery`).
    public static func subject(
        for item: MediaItem,
        providerKind: ProviderKind?,
        seerConnected: Bool,
        parentSeries: MediaItem?,
        allowsDiscovery: Bool = true
    ) -> MediaItem? {
        guard allowsDiscovery, seerConnected, providerKind == .iptv else { return nil }
        switch item.kind {
        case .movie:
            return item.requestTMDbID == nil ? nil : item
        case .series:
            return item.requestTMDbID == nil ? nil : item
        case .episode:
            guard (item.seasonNumber ?? 0) > 0,
                  let series = parentSeries, series.kind == .series,
                  series.requestTMDbID != nil else { return nil }
            return series
        default:
            return nil
        }
    }

    /// Maps Seerr's state for the subject to a button. `availability == nil`
    /// (still loading, lookup failed, unknown TMDB id) hides the button, as does
    /// anything Seerr already has or cannot take. An episode follows its own
    /// season's entry.
    public static func presentation(
        for item: MediaItem,
        availability: MediaRequestAvailability?,
        optimisticStatus: MediaAvailabilityStatus? = nil
    ) -> Presentation? {
        guard let availability else { return nil }
        switch item.kind {
        case .movie:
            // An optimistic status only bridges Seerr's eventually consistent reads
            // while the title is still untracked.
            let status = availability.status.isRequestable
                ? (optimisticStatus ?? availability.status) : availability.status
            return map(
                status: status, progress: availability.downloadProgress,
                hasDownloadActivity: availability.hasDownloadActivity,
                releaseDate: item.releaseDate
            )
        case .episode:
            guard let number = item.seasonNumber, number > 0,
                  let season = availability.canonicalNumberedSeasons.first(where: { $0.number == number })
            else { return nil }
            if season.isRequestable { return .request }
            guard season.isInFlight else { return nil }
            if season.hasDownloadActivity, let progress = availability.downloadProgress {
                return .downloading(progress: progress)
            }
            return .requested(awaitingRelease: season.isAwaitingRelease())
        default:
            return nil
        }
    }

    private static func map(
        status: MediaAvailabilityStatus, progress: Double?, hasDownloadActivity: Bool, releaseDate: Date?
    ) -> Presentation? {
        return switch MediaItem.heroCTA(
            availability: status, downloadProgress: progress,
            hasValidatedPlayableSource: false, seerConnected: true,
            releaseDate: releaseDate, hasDownloadActivity: hasDownloadActivity
        ) {
        case .request: .request
        case .requested: .requested(awaitingRelease: false)
        case .awaitingRelease: .requested(awaitingRelease: true)
        case .downloading(let progress): .downloading(progress: progress)
        case .play, .unavailable: nil
        }
    }
}
