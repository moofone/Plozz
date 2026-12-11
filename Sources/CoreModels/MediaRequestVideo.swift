import Foundation

/// The video resolution a Seerr request asks for.
///
/// Like ``MediaRequestAudio``, Seerr has no resolution field: each resolution
/// is a Radarr/Sonarr quality profile whose name contains it (for example
/// "4K", "2160p", "Ultra-HD" or "1080p"). ``bestAvailable`` sends no profile,
/// so the request uses the Seerr default profile, which the admin makes the
/// best quality they want; a specific resolution asks for that profile.
public enum MediaRequestVideo: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case bestAvailable
    case uhd4K
    case fullHD1080p
    case hd720p

    public var id: String { rawValue }

    /// Menu and settings name.
    public var title: LocalizedStringResource {
        switch self {
        case .bestAvailable: "Best Available"
        case .uhd4K: "4K"
        case .fullHD1080p: "1080p"
        case .hd720p: "720p"
        }
    }

    /// Short form after "Request" / "Requested"; `nil` for ``bestAvailable``.
    public var shortTitle: LocalizedStringResource? {
        self == .bestAvailable ? nil : title
    }

    /// The resolution a profile name stands for, or `nil` when it names none
    /// or more than one (such as "HD - 720p/1080p" or "Any").
    public static func resolution(forProfileName profileName: String) -> MediaRequestVideo? {
        let lowered = profileName.lowercased()
        let words = lowered.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let joined = words.joined()
        var found: [MediaRequestVideo] = []
        if words.contains(where: { $0 == "4k" || $0 == "uhd" || $0.hasPrefix("2160") })
            || joined.contains("ultrahd") {
            found.append(.uhd4K)
        }
        if joined.contains("1080") { found.append(.fullHD1080p) }
        if joined.contains("720") { found.append(.hd720p) }
        return found.count == 1 ? found[0] : nil
    }

    /// Whether `profileName` is a profile for this resolution.
    public func matches(profileName: String) -> Bool {
        self != .bestAvailable && Self.resolution(forProfileName: profileName) == self
    }
}

/// The quality profiles of one Radarr/Sonarr server, and which profile a
/// video and audio choice asks for.
///
/// A choice resolves only to a profile named for it, so a request never
/// silently downloads another resolution or audio format. With Best Available
/// video, audio formats are looked up at the resolution of the Seerr default
/// profile, when that profile names one.
public struct MediaRequestQualityCatalog: Equatable, Sendable {
    public struct Profile: Equatable, Hashable, Sendable {
        public let id: Int
        public let name: String

        public init(id: Int, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// What a video and audio choice asks for.
    public enum Resolution: Equatable, Sendable {
        /// The Seerr default profile: send no profile.
        case serverDefault
        case profile(Profile)
        /// No profile on the server is named for the choice.
        case missing
    }

    public let profiles: [Profile]
    public let defaultProfileID: Int?

    public init(profiles: [Profile], defaultProfileID: Int?) {
        self.profiles = profiles
        self.defaultProfileID = defaultProfileID
    }

    private var defaultProfile: Profile? {
        defaultProfileID.flatMap { id in profiles.first { $0.id == id } }
    }

    /// The resolution Best Available stands for, when the default profile names one.
    public var bestAvailableVideo: MediaRequestVideo? {
        defaultProfile.flatMap { MediaRequestVideo.resolution(forProfileName: $0.name) }
    }

    /// Best Available first, then each resolution with its own profile. The
    /// default profile's resolution is left out: Best Available already asks for it.
    public var videoChoices: [MediaRequestVideo] {
        let best = bestAvailableVideo
        return [.bestAvailable] + MediaRequestVideo.allCases.dropFirst().filter { video in
            video != best && resolve(video: video, audio: .bestAvailable) != .missing
        }
    }

    /// Best Available first, then each audio format with a profile at `video`.
    public func audioChoices(for video: MediaRequestVideo) -> [MediaRequestAudio] {
        [.bestAvailable] + MediaRequestAudio.allCases.dropFirst().filter { audio in
            resolve(video: video, audio: audio) != .missing
        }
    }

    /// The choice `video` stands for here: the default profile's resolution
    /// is Best Available, and anything not offered falls back to it.
    public func normalized(_ video: MediaRequestVideo) -> MediaRequestVideo {
        videoChoices.contains(video) ? video : .bestAvailable
    }

    /// The profile a request for `video` and `audio` uses.
    public func resolve(video: MediaRequestVideo, audio: MediaRequestAudio) -> Resolution {
        let best = bestAvailableVideo
        if audio == .bestAvailable, video == .bestAvailable || video == best { return .serverDefault }
        let resolution = video == .bestAvailable ? best : video
        let candidates = profiles.filter { profile in
            if let resolution, MediaRequestVideo.resolution(forProfileName: profile.name) != resolution {
                return false
            }
            return audio == .bestAvailable
                ? MediaRequestAudio.audio(forProfileName: profile.name) == .bestAvailable
                : audio.matches(profileName: profile.name)
        }
        guard !candidates.isEmpty else { return .missing }
        // Prefer the default profile, then the admin's naming family (the
        // default's name without resolution or audio words), then Radarr order.
        let family = defaultProfile.map { Self.family(of: $0.name) }
        let ranked = candidates.enumerated().max { lhs, rhs in
            let left = rank(lhs.element, family: family), right = rank(rhs.element, family: family)
            return left != right ? left < right : lhs.offset > rhs.offset
        }
        return ranked.map { .profile($0.element) } ?? .missing
    }

    private func rank(_ profile: Profile, family: [String]?) -> Int {
        if profile.id == defaultProfileID { return 2 }
        if let family, !family.isEmpty, Self.family(of: profile.name) == family { return 1 }
        return 0
    }

    /// Lowercased words of a profile name that name neither a resolution nor
    /// an audio format: "Plozz 1080p · Atmos" → ["plozz"].
    static func family(of profileName: String) -> [String] {
        profileName.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { word in
                MediaRequestVideo.resolution(forProfileName: word) == nil
                    && MediaRequestAudio.audio(forProfileName: word) == .bestAvailable
                    && !["dts", "hd", "ma", "x"].contains(word)
            }
    }
}
