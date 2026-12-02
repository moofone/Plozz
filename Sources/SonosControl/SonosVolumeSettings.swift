import Foundation

/// Opt-in Sonos volume control. Belongs to this Apple TV (which speaker its
/// HDMI feeds), so it is device-local: not per profile and never synced.
public struct SonosVolumeSettings: Codable, Equatable, Sendable {
    /// When the speaker's reported input format is shown on screen.
    public enum FormatDisplay: String, Codable, CaseIterable, Sendable {
        /// Briefly, with volume changes and whenever the format changes.
        case whenChanged
        /// A small badge that stays on screen.
        case always
    }

    public static let defaultMaximumVolume = 40
    public static let maximumVolumeRange = 5...100

    public var isEnabled: Bool
    public var speaker: SonosSpeaker?
    public var maximumVolume: Int
    public var formatDisplay: FormatDisplay
    /// Sound profiles per speaker, keyed by Sonos UUID: controls differ by model.
    public var deviceProfiles: [String: SonosDeviceProfiles]

    public init(isEnabled: Bool = false, speaker: SonosSpeaker? = nil,
                maximumVolume: Int = SonosVolumeSettings.defaultMaximumVolume,
                formatDisplay: FormatDisplay = .whenChanged,
                deviceProfiles: [String: SonosDeviceProfiles] = [:]) {
        self.isEnabled = isEnabled
        self.speaker = speaker
        self.maximumVolume = min(max(maximumVolume, Self.maximumVolumeRange.lowerBound),
                                 Self.maximumVolumeRange.upperBound)
        self.formatDisplay = formatDisplay
        self.deviceProfiles = deviceProfiles
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            speaker: try container.decodeIfPresent(SonosSpeaker.self, forKey: .speaker),
            maximumVolume: try container.decodeIfPresent(Int.self, forKey: .maximumVolume) ?? Self.defaultMaximumVolume,
            formatDisplay: (try? container.decodeIfPresent(FormatDisplay.self, forKey: .formatDisplay)) ?? .whenChanged,
            deviceProfiles: (try? container.decodeIfPresent([String: SonosDeviceProfiles].self, forKey: .deviceProfiles)) ?? [:]
        )
    }

    /// Control is active only when the user opted in *and* picked a speaker.
    public var activeSpeaker: SonosSpeaker? { isEnabled ? speaker : nil }

    /// Whether the speaker in use has Night Sound. Apple TV's Reduce Loud Sounds
    /// does the same job, so the player stops offering it.
    public var speakerHasNightSound: Bool {
        activeSpeaker.map { SonosSoundControl.nightSound.applies(toModel: $0.model) } ?? false
    }

    /// Profiles for the chosen speaker (empty and off if none yet).
    public var activeProfiles: SonosDeviceProfiles {
        get { speaker.flatMap { deviceProfiles[$0.uuid] } ?? SonosDeviceProfiles() }
        set { if let uuid = speaker?.uuid { deviceProfiles[uuid] = newValue } }
    }

    public static let disabled = SonosVolumeSettings()
}

public struct SonosVolumeSettingsStore {
    public static let storageKey = "com.plozz.sonosVolume"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> SonosVolumeSettings {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode(SonosVolumeSettings.self, from: data) else {
            return .disabled
        }
        return decoded
    }

    public func save(_ settings: SonosVolumeSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
