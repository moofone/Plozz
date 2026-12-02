import Foundation

/// What kind of content is playing, as far as sound profiles care.
public enum SonosContentCategory: String, Codable, CaseIterable, Sendable {
    case movies
    case tvShows
    case liveTV
    case music
    case otherVideo
}

/// One profile: each control is either absent ("Don't change") or a target.
public struct SonosSoundProfile: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var controls: [SonosSoundControl: Int]
    /// Volume to move to when the profile is applied.
    public var startVolume: Int?
    /// While active, the volume is brought back down to this if it rises above.
    public var volumeLimit: Int?

    public init(isEnabled: Bool = false, controls: [SonosSoundControl: Int] = [:],
                startVolume: Int? = nil, volumeLimit: Int? = nil) {
        self.isEnabled = isEnabled
        self.controls = controls.filter { $0.key.range.contains($0.value) }
        self.startVolume = startVolume.map { min(max($0, 0), 100) }
        self.volumeLimit = volumeLimit.map { min(max($0, 0), 100) }
    }

    public var isEmpty: Bool { controls.isEmpty && startVolume == nil && volumeLimit == nil }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Unknown control names (from a newer build) are skipped, not fatal.
        let raw = (try? container.decodeIfPresent([String: Int].self, forKey: .controls)) ?? [:]
        var controls: [SonosSoundControl: Int] = [:]
        for (key, value) in raw { if let control = SonosSoundControl(rawValue: key) { controls[control] = value } }
        self.init(
            isEnabled: (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? false,
            controls: controls,
            startVolume: try? container.decodeIfPresent(Int.self, forKey: .startVolume),
            volumeLimit: try? container.decodeIfPresent(Int.self, forKey: .volumeLimit)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(Dictionary(uniqueKeysWithValues: controls.map { ($0.key.rawValue, $0.value) }), forKey: .controls)
        try container.encodeIfPresent(startVolume, forKey: .startVolume)
        try container.encodeIfPresent(volumeLimit, forKey: .volumeLimit)
    }

    private enum CodingKeys: String, CodingKey { case isEnabled, controls, startVolume, volumeLimit }
}

/// Night hours layered on top of the content profile.
public struct SonosNightProfile: Codable, Equatable, Sendable {
    public var profile: SonosSoundProfile
    /// Minutes after midnight, local time. The window may cross midnight.
    public var startMinute: Int
    public var endMinute: Int

    public init(profile: SonosSoundProfile = SonosSoundProfile(), startMinute: Int = 22 * 60, endMinute: Int = 7 * 60) {
        self.profile = profile
        self.startMinute = min(max(startMinute, 0), 1439)
        self.endMinute = min(max(endMinute, 0), 1439)
    }

    public func contains(minute: Int) -> Bool {
        if startMinute == endMinute { return false }
        if startMinute < endMinute { return minute >= startMinute && minute < endMinute }
        return minute >= startMinute || minute < endMinute
    }
}

/// All profiles for one speaker. Controls differ per model, so profiles are
/// kept per speaker (by its stable Sonos UUID).
public struct SonosDeviceProfiles: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var profiles: [SonosContentCategory: SonosSoundProfile]
    public var night: SonosNightProfile
    /// Controls this speaker answered when probed; `nil` until probed.
    public var supportedControls: Set<SonosSoundControl>?

    public init(isEnabled: Bool = false, profiles: [SonosContentCategory: SonosSoundProfile] = [:],
                night: SonosNightProfile = SonosNightProfile(), supportedControls: Set<SonosSoundControl>? = nil) {
        self.isEnabled = isEnabled
        self.profiles = profiles
        self.night = night
        self.supportedControls = supportedControls
    }

    public func profile(_ category: SonosContentCategory) -> SonosSoundProfile {
        profiles[category] ?? SonosSoundProfile()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container.decodeIfPresent([String: SonosSoundProfile].self, forKey: .profiles)) ?? [:]
        var profiles: [SonosContentCategory: SonosSoundProfile] = [:]
        for (key, value) in raw { if let category = SonosContentCategory(rawValue: key) { profiles[category] = value } }
        let supported = (try? container.decodeIfPresent([String].self, forKey: .supportedControls))
            .map { Set($0.compactMap(SonosSoundControl.init(rawValue:))) }
        self.init(
            isEnabled: (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? false,
            profiles: profiles,
            night: (try? container.decodeIfPresent(SonosNightProfile.self, forKey: .night)) ?? SonosNightProfile(),
            supportedControls: supported
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(Dictionary(uniqueKeysWithValues: profiles.map { ($0.key.rawValue, $0.value) }), forKey: .profiles)
        try container.encode(night, forKey: .night)
        try container.encodeIfPresent(supportedControls.map { $0.map(\.rawValue).sorted() }, forKey: .supportedControls)
    }

    private enum CodingKeys: String, CodingKey { case isEnabled, profiles, night, supportedControls }
}

/// The resolved targets for one moment: content profile, then Night on top.
public struct SonosSoundTargets: Equatable, Sendable {
    public var controls: [SonosSoundControl: Int] = [:]
    public var startVolume: Int?
    public var volumeLimit: Int?

    public static let none = SonosSoundTargets()

    /// - Parameters:
    ///   - maximumVolume: the global cap; no target or limit exceeds it.
    public static func resolve(_ device: SonosDeviceProfiles, category: SonosContentCategory?,
                               minuteOfDay: Int, maximumVolume: Int) -> SonosSoundTargets {
        guard device.isEnabled, let category else { return .none }
        var targets = SonosSoundTargets()
        var layers: [SonosSoundProfile] = []
        let content = device.profile(category)
        if content.isEnabled { layers.append(content) }
        if device.night.profile.isEnabled, device.night.contains(minute: minuteOfDay) { layers.append(device.night.profile) }
        for layer in layers {
            targets.controls.merge(layer.controls) { _, new in new }
            if let volume = layer.startVolume { targets.startVolume = volume }
            if let limit = layer.volumeLimit { targets.volumeLimit = limit }
        }
        if let supported = device.supportedControls {
            targets.controls = targets.controls.filter { supported.contains($0.key) }
        }
        targets.startVolume = targets.startVolume.map { min($0, maximumVolume) }
        targets.volumeLimit = targets.volumeLimit.map { min($0, maximumVolume) }
        if let limit = targets.volumeLimit, let start = targets.startVolume, start > limit {
            targets.startVolume = limit
        }
        return targets
    }
}
