import Foundation

/// Which original Plozz illustration represents a speaker. Raw values are
/// asset names. Models are matched by Sonos's own model name; unknown models
/// fall back to a generic speaker rather than a wrong silhouette.
public enum SonosSpeakerArtwork: String, Sendable, CaseIterable {
    /// Long oval tube (Arc, Arc Ultra).
    case arc = "SonosArcUltra"
    /// Wide oval face with a pinched waist (Era 300).
    case era300 = "SonosEra300"
    /// Rounded cube with a vertical through-opening (Sub Gen 1–4).
    case sub = "SonosSub"
    /// Cylinder with a horizontal through-slot (Sub Mini).
    case subMini = "SonosSubMini"
    /// Large landscape box (Play:5 Gen 2, Five).
    case play5 = "SonosPlay5"
    case generic = "SonosSpeaker"

    public init(model: String) {
        let name = model.lowercased().replacingOccurrences(of: "sonos ", with: "")
        if name.hasPrefix("arc") { self = .arc }
        else if name.hasPrefix("era 300") { self = .era300 }
        else if name.hasPrefix("sub mini") { self = .subMini }
        else if name == "sub" || name.hasPrefix("sub ") { self = .sub }
        else if name == "play:5" || name == "five" { self = .play5 }
        else { self = .generic }
    }
}
