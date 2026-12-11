import Foundation

/// The video resolution a Seerr request asks for.
///
/// Like ``MediaRequestAudio``, Seerr has no resolution field: each resolution
/// is a Radarr/Sonarr quality profile whose name contains it (for example
/// "4K", "2160p", "Ultra-HD" or "1080p"). ``bestAvailable`` sends no profile,
/// so the request uses the Seerr default profile, which the admin makes the
/// best quality they want; a resolution asks for that profile, which takes the
/// best release up to that resolution.
public enum MediaRequestVideo: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case bestAvailable
    case uhd4K
    case fullHD1080p
    case hd720p

    public var id: String { rawValue }

    /// Menu, pill and settings name. A resolution profile takes the best
    /// release up to that resolution and upgrades until it gets there.
    public var title: LocalizedStringResource {
        switch self {
        case .bestAvailable: "Best Available"
        case .uhd4K: "Up to 4K"
        case .fullHD1080p: "Up to 1080p"
        case .hd720p: "Up to 720p"
        }
    }

    /// The bare resolution, after "Requested" or beside Best Available;
    /// `nil` for ``bestAvailable``.
    public var shortTitle: LocalizedStringResource? {
        switch self {
        case .bestAvailable: nil
        case .uhd4K: "4K"
        case .fullHD1080p: "1080p"
        case .hd720p: "720p"
        }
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
/// When the Seerr default profile's name starts with a family word shared by
/// other profiles ("Plozz Best", "Plozz 4K", "Plozz Best · Atmos"), choices
/// resolve only within that family, so the admin's own profiles win over
/// built-ins such as "Ultra-HD". Without a family, every profile counts.
///
/// A choice resolves only to a profile named for it, so a request never
/// silently downloads another resolution or audio format. With Best Available
/// video, an audio format is a profile at the default profile's resolution or
/// one naming no resolution ("Plozz Best · Atmos").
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

    /// The profiles choices resolve within: the default profile's family when
    /// another profile shares it, else all of them.
    var candidateProfiles: [Profile] {
        guard let family = defaultProfile.flatMap({ Self.familyWord(of: $0.name) }) else { return profiles }
        let members = profiles.filter { Self.words(of: $0.name).first == family }
        return members.count > 1 ? members : profiles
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
        let wanted = video == best ? MediaRequestVideo.bestAvailable : video
        let matching = candidateProfiles.filter { profile in
            let resolution = MediaRequestVideo.resolution(forProfileName: profile.name)
            if wanted != .bestAvailable {
                guard resolution == wanted else { return false }
            } else if let best, let resolution, resolution != best {
                return false
            }
            return audio == .bestAvailable
                ? MediaRequestAudio.audio(forProfileName: profile.name) == .bestAvailable
                : audio.matches(profileName: profile.name)
        }
        // Prefer the default profile, then one at the default's resolution
        // (both naming none counts), then server order.
        let ranked = matching.enumerated().max { lhs, rhs in
            let left = rank(lhs.element, best: best), right = rank(rhs.element, best: best)
            return left != right ? left < right : lhs.offset > rhs.offset
        }
        return ranked.map { .profile($0.element) } ?? .missing
    }

    private func rank(_ profile: Profile, best: MediaRequestVideo?) -> Int {
        if profile.id == defaultProfileID { return 2 }
        return MediaRequestVideo.resolution(forProfileName: profile.name) == best ? 1 : 0
    }

    private static func words(of profileName: String) -> [String] {
        profileName.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The first word of a profile name when it names the admin's family
    /// rather than a quality: "Plozz Best" → "plozz"; "HD-1080p" → `nil`.
    static func familyWord(of profileName: String) -> String? {
        guard let first = words(of: profileName).first,
              MediaRequestVideo.resolution(forProfileName: first) == nil,
              MediaRequestAudio.audio(forProfileName: first) == .bestAvailable,
              !qualityWords.contains(first)
        else { return nil }
        return first
    }

    private static let qualityWords: Set<String> = [
        "any", "sd", "hd", "uhd", "ultra", "hdtv", "web", "webdl", "webrip", "bluray", "remux", "dvd", "dts",
    ]
}
