import Foundation

/// What a Sonos home-theater speaker reports it is receiving on HDMI/optical,
/// as returned in `GetZoneInfo`'s `HTAudioIn` field.
///
/// This is the speaker's own report. Plozz only displays it; nothing here
/// feeds back into Plozz's demux, decoding or audio output.
public struct SonosInputFormat: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case noInput
        case silent
        case pcm
        case dolbyDigital
        case dolbyDigitalPlus
        case dolbyTrueHD
        case dolbyMAT
        case dts
        case unknown
    }

    public let code: Int
    public let label: String
    public let kind: Kind
    public let isAtmos: Bool

    public init(code: Int) {
        self.code = code
        if let known = Self.table[code] {
            (label, kind, isAtmos) = known
        } else {
            (label, kind, isAtmos) = ("Unknown format (\(code))", .unknown, false)
        }
    }

    /// True when the speaker is receiving an audio signal at all.
    public var hasSignal: Bool {
        switch kind {
        case .noInput, .silent, .unknown: false
        default: true
        }
    }

    // Codes as observed from Sonos firmware and catalogued by the SoCo project.
    private static let table: [Int: (String, Kind, Bool)] = [
        0: ("No input connected", .noInput, false),
        2: ("Stereo", .pcm, false),
        7: ("Dolby 2.0", .dolbyDigital, false),
        18: ("Dolby 5.1", .dolbyDigital, false),
        21: ("No input", .noInput, false),
        22: ("No audio", .silent, false),
        59: ("Dolby Atmos (DD+)", .dolbyDigitalPlus, true),
        61: ("Dolby Atmos (TrueHD)", .dolbyTrueHD, true),
        63: ("Dolby Atmos (MAT 2.0)", .dolbyMAT, true),
        33_554_434: ("PCM 2.0", .pcm, false),
        33_554_454: ("PCM 2.0 (silent)", .silent, false),
        33_554_488: ("Dolby 2.0", .dolbyDigital, false),
        33_554_490: ("Dolby Digital Plus 2.0", .dolbyDigitalPlus, false),
        33_554_492: ("Dolby TrueHD 2.0", .dolbyTrueHD, false),
        33_554_494: ("Dolby Multichannel PCM 2.0", .dolbyMAT, false),
        84_934_658: ("Multichannel PCM 5.1", .pcm, false),
        84_934_713: ("Dolby 5.1", .dolbyDigital, false),
        84_934_714: ("Dolby Digital Plus 5.1", .dolbyDigitalPlus, false),
        84_934_716: ("Dolby TrueHD 5.1", .dolbyTrueHD, false),
        84_934_718: ("Dolby Multichannel PCM 5.1", .dolbyMAT, false),
        84_934_721: ("DTS 5.1", .dts, false),
        118_489_090: ("Multichannel PCM 7.1", .pcm, false),
        118_489_146: ("Dolby Digital Plus 7.1", .dolbyDigitalPlus, false),
        118_489_148: ("Dolby TrueHD 7.1", .dolbyTrueHD, false),
    ]
}
