import Foundation
import Observation

/// Where a provider title's poster and backdrop may come from, for providers whose own artwork is unreliable
/// (IPTV panels brand many of theirs with "4K"/"8K" banners).
public enum ArtworkSource: String, CaseIterable, Codable, Hashable, Sendable {
    /// TMDB's artwork for the title, found by the TMDB id the provider reports.
    case tmdb
    /// The artwork the provider lists itself.
    case provider
}

/// An ordered list split by a "Disabled" divider, the same model as the metadata-provider list: sources above the
/// divider are used in order, sources below it never are. Stored as raw values so a record written by a build that
/// knows another source still decodes.
public struct ArtworkSourceSettings: Codable, Equatable, Sendable {
    /// The order a new install uses: TMDB first, the provider's own artwork when TMDB cannot identify the title.
    public static let defaultOrder: [ArtworkSource] = [.tmdb, .provider]
    public static let `default` = ArtworkSourceSettings()

    public var enabledOrder: [String]
    public var disabledOrder: [String]

    public init(enabledOrder: [String] = [], disabledOrder: [String] = []) {
        self.enabledOrder = enabledOrder
        self.disabledOrder = disabledOrder
    }

    public init(enabled: [ArtworkSource], disabled: [ArtworkSource] = []) {
        self.init(enabledOrder: enabled.map(\.rawValue), disabledOrder: disabled.map(\.rawValue))
    }

    /// Both sections with every known source exactly once: saved placements first, unknown values dropped, and a
    /// source the record never named enabled at the end in default order.
    public var sections: OrderedVisibilityList.Sections<ArtworkSource> {
        var seen = Set<ArtworkSource>()
        let disabled = disabledOrder.compactMap(ArtworkSource.init(rawValue:)).filter { seen.insert($0).inserted }
        var enabled = enabledOrder.compactMap(ArtworkSource.init(rawValue:)).filter { seen.insert($0).inserted }
        enabled += Self.defaultOrder.filter { seen.insert($0).inserted }
        return .init(enabled: enabled, disabled: disabled)
    }

    /// The sources in use, highest priority first.
    public var enabledSources: [ArtworkSource] { sections.enabled }

    public func isEnabled(_ source: ArtworkSource) -> Bool { enabledSources.contains(source) }

    public mutating func setSections(_ sections: OrderedVisibilityList.Sections<ArtworkSource>) {
        enabledOrder = sections.enabled.map(\.rawValue)
        disabledOrder = sections.disabled.map(\.rawValue)
    }

    private enum CodingKeys: String, CodingKey { case enabledOrder, disabledOrder }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabledOrder = try container.decodeIfPresent([String].self, forKey: .enabledOrder) ?? []
        disabledOrder = try container.decodeIfPresent([String].self, forKey: .disabledOrder) ?? []
    }
}

public protocol ArtworkSourceSettingsStoring: Sendable {
    func load() -> ArtworkSourceSettings
    func save(_ settings: ArtworkSourceSettings)
}

public final class ArtworkSourceSettingsStore: ArtworkSourceSettingsStoring, @unchecked Sendable {
    public static let didChange = Notification.Name("com.plozz.artworkSourceSettingsDidChange")
    static let key = "com.plozz.artworkSourceSettings"

    private let defaults: UserDefaults
    private let key: String

    /// - Parameter namespace: per-profile scope; `nil` is the household-wide record.
    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(Self.key, namespace: namespace)
    }

    public func load() -> ArtworkSourceSettings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ArtworkSourceSettings.self, from: $0) } ?? .default
    }

    public func save(_ settings: ArtworkSourceSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

/// Two-way binding for the Settings page; every change is saved at once.
@MainActor
@Observable
public final class ArtworkSourceSettingsModel {
    public var settings: ArtworkSourceSettings {
        didSet { if settings != oldValue { store.save(settings) } }
    }

    private let store: ArtworkSourceSettingsStoring

    public init(store: ArtworkSourceSettingsStoring = ArtworkSourceSettingsStore()) {
        self.store = store
        self.settings = store.load()
    }

    public func resetToDefaults() { settings = .default }
}
