import Foundation

/// The audio a Seerr movie request asks for.
///
/// Seerr has no audio field: each specific format is a Radarr quality profile
/// whose name contains the format (for example "Atmos" or "1080p · TrueHD"),
/// set up once by the Radarr admin. ``bestAvailable`` sends no profile, so the
/// request uses the Seerr default profile exactly as before; the admin makes
/// that default a "best audio" profile that ranks formats and upgrades later.
/// A specific format only downloads a release that has it.
public enum MediaRequestAudio: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case bestAvailable
    case dolbyAtmos
    case trueHD
    case dtsX
    case dtsHDMA

    public var id: String { rawValue }

    /// Menu and settings name.
    public var title: LocalizedStringResource {
        switch self {
        case .bestAvailable: "Best Available"
        case .dolbyAtmos: "Dolby Atmos"
        case .trueHD: "TrueHD"
        case .dtsX: "DTS:X"
        case .dtsHDMA: "DTS-HD MA"
        }
    }

    /// Short form after "Request" / "Requested"; `nil` for ``bestAvailable``,
    /// which keeps today's plain label.
    public var shortTitle: LocalizedStringResource? {
        switch self {
        case .bestAvailable: nil
        case .dolbyAtmos: "Atmos"
        case .trueHD: "TrueHD"
        case .dtsX: "DTS:X"
        case .dtsHDMA: "DTS-HD MA"
        }
    }

    /// Whether a Radarr quality profile named `profileName` is this format's
    /// profile. Letters and digits only, case-insensitive, so "TrueHD",
    /// "True-HD" and "1080p · truehd" all match. ``bestAvailable`` never matches
    /// a profile; it means the Seerr default.
    ///
    /// Atmos is usually carried by TrueHD, so a profile naming both is the
    /// Atmos profile, not the TrueHD one.
    public func matches(profileName: String) -> Bool {
        let name = Self.normalized(profileName)
        switch self {
        case .bestAvailable:
            return false
        case .dolbyAtmos:
            return name.contains("atmos")
        case .trueHD:
            return name.contains("truehd") && !name.contains("atmos")
        case .dtsX:
            return name.contains("dtsx")
        case .dtsHDMA:
            return name.contains("dtshd") && !name.contains("dtsx")
        }
    }

    /// The specific formats with a profile among `profileNames`, in menu order,
    /// after ``bestAvailable``. Only ``bestAvailable`` when none match.
    public static func choices<Names: Sequence>(profileNames: Names) -> [MediaRequestAudio]
    where Names.Element == String {
        let names = Array(profileNames)
        return [.bestAvailable] + allCases.dropFirst().filter { audio in
            names.contains { audio.matches(profileName: $0) }
        }
    }

    /// The format a request's profile stands for: the specific format whose
    /// profile it is, otherwise ``bestAvailable``.
    public static func audio(forProfileName profileName: String) -> MediaRequestAudio {
        allCases.dropFirst().first { $0.matches(profileName: profileName) } ?? .bestAvailable
    }

    private static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}

/// What a detail page needs to show the audio choice for one title.
public struct MediaRequestAudioState: Equatable, Sendable {
    /// ``MediaRequestAudio/bestAvailable`` first, then the formats the Radarr
    /// server has a profile for. Fewer than two choices hides the menu.
    public var choices: [MediaRequestAudio]
    /// What Request will ask for: this title's pick, else the profile default.
    public var selected: MediaRequestAudio
    /// The format of the title's open request, when it asked for a specific one.
    public var requested: MediaRequestAudio?
    /// Whether that request still awaits approval. Seerr changes only pending
    /// requests; an approved one has already been sent to Radarr.
    public var requestIsPending: Bool

    public init(
        choices: [MediaRequestAudio], selected: MediaRequestAudio,
        requested: MediaRequestAudio? = nil, requestIsPending: Bool = false
    ) {
        self.choices = choices
        self.selected = selected
        self.requested = requested
        self.requestIsPending = requestIsPending
    }

    /// Whether the menu is worth showing.
    public var offersChoice: Bool { choices.count > 1 }

    /// Whether the open request waits for a specific format and Seerr can
    /// still change it, which it allows only before approval.
    public var canSwitchToBestAvailable: Bool {
        guard let requested, requestIsPending else { return false }
        return requested != .bestAvailable
    }
}
