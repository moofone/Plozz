import Foundation

/// Whether a lineup has a programme guide at all, for choosing between the guide and the channel list
/// (`LiveTVGuideDisplay.shown`). A channel without listings in a lineup that has a guide is not "no guide": the guide shows
/// that channel's gap. Only a lineup where nothing can supply listings is.
public enum LiveTVGuideAvailability: Equatable, Sendable {
    /// Sources are still loading or haven't said what they offer: keep what is shown.
    case unknown
    case available
    /// Nothing supplies listings for these channels.
    case none

    public struct Inputs: Equatable, Sendable {
        /// Plozz library channels have schedules, which are a guide.
        public var includesLibraryChannels: Bool
        /// An enabled, available media server exposes a guide lookup (its listings may still be arriving).
        public var serverOffersGuide: Bool
        /// Every enabled source has finished loading (or failed) and every server has said what it offers.
        public var isSettled: Bool
        /// A configured, declared or discovered XMLTV guide exists for an enabled playlist.
        public var hasGuideSource: Bool
        /// Every enabled guide source has loaded successfully.
        public var guideSourcesLoaded: Bool
        /// Channels the loaded guides have listings for.
        public var guideChannelCount: Int

        public init(
            includesLibraryChannels: Bool, serverOffersGuide: Bool, isSettled: Bool, hasGuideSource: Bool,
            guideSourcesLoaded: Bool, guideChannelCount: Int
        ) {
            self.includesLibraryChannels = includesLibraryChannels
            self.serverOffersGuide = serverOffersGuide
            self.isSettled = isSettled
            self.hasGuideSource = hasGuideSource
            self.guideSourcesLoaded = guideSourcesLoaded
            self.guideChannelCount = guideChannelCount
        }
    }

    public static func resolve(_ inputs: Inputs) -> LiveTVGuideAvailability {
        if inputs.includesLibraryChannels || inputs.serverOffersGuide { return .available }
        guard inputs.isSettled else { return .unknown }
        if !inputs.hasGuideSource { return .none }
        // A guide that loaded and names none of these channels is no guide. One that failed stays: the guide reports the failure.
        if inputs.guideSourcesLoaded && inputs.guideChannelCount == 0 { return .none }
        return .available
    }

    /// The answer to show once sources say `new`. Sources being read again say nothing yet, so the last answer stands while
    /// there are channels to show; otherwise every refresh would swap the channel list for the guide and back.
    public func updated(to new: LiveTVGuideAvailability, hasChannels: Bool) -> LiveTVGuideAvailability {
        new == .unknown && hasChannels ? self : new
    }
}
