import Foundation

/// Every speaker sound setting a profile may change. A closed list: anything
/// not here (absolute volume, playback, grouping, calibration, LEDs) cannot
/// be written by Plozz.
///
/// Raw values are stable storage keys.
public enum SonosSoundControl: String, Codable, CaseIterable, Sendable, Comparable {
    /// Ultra soundbars: on/off switch (paired with a level).
    case speechEnhancement
    /// Ultra soundbars: 1 Low, 2 Medium, 3 High, 4 Max.
    case speechEnhancementLevel
    /// Other soundbars (Arc, Beam, Ray): plain on/off speech enhancement.
    case speechEnhancementBasic
    case nightSound
    case bass
    case treble
    case loudness
    case surrounds
    case surroundLevelTV
    case surroundLevelMusic
    case musicSurroundMode
    case heightLevel
    case sub
    case subLevel
    case dialogSync

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    enum Wire: Sendable {
        case eq(String)
        case bass
        case treble
        case loudness
    }

    var wire: Wire {
        switch self {
        case .speechEnhancement: .eq("SpeechEnhanceEnabled")
        case .speechEnhancementLevel, .speechEnhancementBasic: .eq("DialogLevel")
        case .nightSound: .eq("NightMode")
        case .bass: .bass
        case .treble: .treble
        case .loudness: .loudness
        case .surrounds: .eq("SurroundEnable")
        case .surroundLevelTV: .eq("SurroundLevel")
        case .surroundLevelMusic: .eq("MusicSurroundLevel")
        case .musicSurroundMode: .eq("SurroundMode")
        case .heightLevel: .eq("HeightChannelLevel")
        case .sub: .eq("SubEnable")
        case .subLevel: .eq("SubGain")
        case .dialogSync: .eq("AudioDelay")
        }
    }

    /// Values Plozz will send. Anything else is rejected before any request.
    public var range: ClosedRange<Int> {
        switch self {
        case .speechEnhancement, .speechEnhancementBasic, .nightSound, .loudness, .surrounds, .musicSurroundMode, .sub: 0...1
        // 0 is what the speaker may report with speech enhancement off; it is
        // accepted so an original value can be restored. Profiles offer 1…4.
        case .speechEnhancementLevel: 0...4
        case .bass, .treble, .heightLevel: -10...10
        case .surroundLevelTV, .surroundLevelMusic, .subLevel: -15...15
        case .dialogSync: 0...5
        }
    }

    /// Values a profile can choose.
    public var choices: ClosedRange<Int> {
        self == .speechEnhancementLevel ? 1...4 : range
    }

    public var isSwitch: Bool { range == 0...1 && self != .musicSurroundMode }

    /// Settings that must be written before others, so the speaker never
    /// briefly runs a stale value (a level before its on/off switch).
    var writeOrder: Int {
        switch self {
        case .speechEnhancementLevel, .surroundLevelTV, .surroundLevelMusic, .subLevel: 0
        default: 1
        }
    }

    /// Whether this control makes sense on a model at all. Some speakers
    /// answer reads for hardware they don't have (a Play:5 reports a height
    /// level), so a successful read alone isn't enough.
    public func applies(toModel model: String) -> Bool {
        let name = model.lowercased()
        let isUltra = name.hasSuffix("ultra")
        let isHomeTheater = ["arc", "beam", "ray", "amp"].contains { name.contains($0) }
        switch self {
        case .speechEnhancement, .speechEnhancementLevel: return isUltra
        case .speechEnhancementBasic: return isHomeTheater && !isUltra
        case .nightSound, .surrounds, .surroundLevelTV, .surroundLevelMusic, .musicSurroundMode, .dialogSync:
            return isHomeTheater
        case .heightLevel: return name.contains("arc") || name.contains("era 300") || name.contains("beam")
        case .bass, .treble, .loudness, .sub, .subLevel: return true
        }
    }
}
