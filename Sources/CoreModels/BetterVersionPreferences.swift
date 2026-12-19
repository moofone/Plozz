import Foundation

/// How Plozz checks for higher-quality copies and request/upgrade options once playback starts.
public enum BetterVersionPlaybackPromptMode: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    /// Start playback immediately, inspect live stream metadata and search all sources in the
    /// background, then show a timed countdown prompt if a better version is found.
    case automatic
    /// Do not show an automatic popup during playback; viewers can still open Better Version
    /// from the playback Info panel or detail screen at any time.
    case manualOnly
    /// Disable automatic post-play discovery.
    case off

    public var id: String { rawValue }

    public var title: LocalizedStringResource {
        switch self {
        case .automatic: "Ask During Playback"
        case .manualOnly: "Manual From Info Only"
        case .off: "Off"
        }
    }

    public var summary: LocalizedStringResource {
        switch self {
        case .automatic:
            "Start playing immediately, check all sources and Seerr in the background, and show a timed prompt when a better copy is found."
        case .manualOnly:
            "Start playing without a popup. Open Better Version from the playback Info panel whenever you want to compare or request."
        case .off:
            "Do not check for better versions automatically during playback."
        }
    }
}

/// The viewer's definition of a "best" copy for one media category (Movies or TV).
public struct BetterVersionQualityTarget: Codable, Equatable, Hashable, Sendable {
    public var video: MediaRequestVideo
    public var audio: MediaRequestAudio
    public var preferHDR: Bool
    /// When `true`, `.iso` and disc-folder copies are excluded from "best" recommendations
    /// and a non-ISO copy can replace a playing disc image.
    public var excludeDiscImages: Bool

    public init(
        video: MediaRequestVideo,
        audio: MediaRequestAudio = .bestAvailable,
        preferHDR: Bool = true,
        excludeDiscImages: Bool = true
    ) {
        self.video = video
        self.audio = audio
        self.preferHDR = preferHDR
        self.excludeDiscImages = excludeDiscImages
    }

    /// Movies default to non-ISO 4K HDR with the best available audio.
    public static let defaultMovie = BetterVersionQualityTarget(
        video: .uhd4K,
        audio: .bestAvailable,
        preferHDR: true,
        excludeDiscImages: true
    )

    /// TV defaults to non-ISO 1080p with the best available audio.
    public static let defaultTV = BetterVersionQualityTarget(
        video: .fullHD1080p,
        audio: .bestAvailable,
        preferHDR: false,
        excludeDiscImages: true
    )

    /// Minimum effective vertical lines required to satisfy `video`, or `nil` for `.bestAvailable`.
    public var minimumResolutionLines: Int? {
        switch video {
        case .uhd4K: 2000
        case .fullHD1080p: 1000
        case .hd720p: 700
        case .bestAvailable: nil
        }
    }

    /// Maximum preferred resolution lines when a viewer deliberately caps a category (for example,
    /// picking 1080p as their "best TV" target so 4K remuxes are not aggressively pushed over a
    /// solid 1080p copy). `nil` for 4K or `.bestAvailable`.
    public var targetCeilingLines: Int? {
        switch video {
        case .fullHD1080p: 1440
        case .hd720p: 1000
        case .uhd4K, .bestAvailable: nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case video, audio, preferHDR, excludeDiscImages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.video = (try? container.decodeIfPresent(MediaRequestVideo.self, forKey: .video)) ?? .bestAvailable
        self.audio = (try? container.decodeIfPresent(MediaRequestAudio.self, forKey: .audio)) ?? .bestAvailable
        self.preferHDR = (try? container.decodeIfPresent(Bool.self, forKey: .preferHDR)) ?? true
        self.excludeDiscImages = (try? container.decodeIfPresent(Bool.self, forKey: .excludeDiscImages)) ?? true
    }
}

/// Profile-scoped preferences for concurrent post-play better-version discovery and
/// separate Movie vs TV quality targets.
public struct BetterVersionPreferences: Codable, Equatable, Hashable, Sendable {
    public var promptMode: BetterVersionPlaybackPromptMode
    /// Generous background discovery timeout in seconds while playback runs uninterrupted.
    public var searchTimeoutSeconds: Int
    /// Auto-dismiss countdown in seconds for the in-player prompt when untouched.
    public var promptCountdownSeconds: Int
    /// Maximum better options surfaced per source (top 1-2 per server/NAS).
    public var maxOptionsPerSource: Int
    public var movieTarget: BetterVersionQualityTarget
    public var tvTarget: BetterVersionQualityTarget

    public static let searchTimeoutOptions: [Int] = [5, 10, 15, 20]
    public static let promptCountdownOptions: [Int] = [8, 12, 15, 20]
    public static let maxOptionsPerSourceOptions: [Int] = [1, 2, 3]

    public init(
        promptMode: BetterVersionPlaybackPromptMode = .automatic,
        searchTimeoutSeconds: Int = 10,
        promptCountdownSeconds: Int = 12,
        maxOptionsPerSource: Int = 2,
        movieTarget: BetterVersionQualityTarget = .defaultMovie,
        tvTarget: BetterVersionQualityTarget = .defaultTV
    ) {
        self.promptMode = promptMode
        self.searchTimeoutSeconds = Self.boundedSearchTimeout(searchTimeoutSeconds)
        self.promptCountdownSeconds = Self.boundedCountdown(promptCountdownSeconds)
        self.maxOptionsPerSource = Self.boundedOptionsPerSource(maxOptionsPerSource)
        self.movieTarget = movieTarget
        self.tvTarget = tvTarget
    }

    public static let `default` = BetterVersionPreferences()

    public func target(for kind: MediaItemKind) -> BetterVersionQualityTarget {
        switch kind {
        case .movie: movieTarget
        case .episode, .series, .season: tvTarget
        default: movieTarget
        }
    }

    public var isAutomaticDiscoveryEnabled: Bool {
        promptMode == .automatic
    }

    public var defersPrePlayCrossSourceDiscovery: Bool {
        promptMode != .off
    }

    private static func boundedSearchTimeout(_ value: Int) -> Int {
        min(30, max(3, value))
    }

    private static func boundedCountdown(_ value: Int) -> Int {
        min(30, max(5, value))
    }

    private static func boundedOptionsPerSource(_ value: Int) -> Int {
        min(3, max(1, value))
    }

    private enum CodingKeys: String, CodingKey {
        case promptMode
        case searchTimeoutSeconds
        case promptCountdownSeconds
        case maxOptionsPerSource
        case movieTarget
        case tvTarget
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = BetterVersionPreferences.default
        self.promptMode = (try? container.decodeIfPresent(BetterVersionPlaybackPromptMode.self, forKey: .promptMode))
            ?? defaults.promptMode
        self.searchTimeoutSeconds = Self.boundedSearchTimeout(
            (try? container.decodeIfPresent(Int.self, forKey: .searchTimeoutSeconds)) ?? defaults.searchTimeoutSeconds
        )
        self.promptCountdownSeconds = Self.boundedCountdown(
            (try? container.decodeIfPresent(Int.self, forKey: .promptCountdownSeconds)) ?? defaults.promptCountdownSeconds
        )
        self.maxOptionsPerSource = Self.boundedOptionsPerSource(
            (try? container.decodeIfPresent(Int.self, forKey: .maxOptionsPerSource)) ?? defaults.maxOptionsPerSource
        )
        self.movieTarget = (try? container.decodeIfPresent(BetterVersionQualityTarget.self, forKey: .movieTarget))
            ?? defaults.movieTarget
        self.tvTarget = (try? container.decodeIfPresent(BetterVersionQualityTarget.self, forKey: .tvTarget))
            ?? defaults.tvTarget
    }
}
