import Foundation

/// Which listings a guide fetch asks, and in what order: the provider's own guide and the user's extra guides. Schedules Direct is not
/// a Live TV guide source today, so it has no place here.
///
/// The standard value is what the app always did: the provider's own guide first, the extra guides filling the rows it has nothing
/// for. The guide fetch reads it (`IPTVProvider.retrieveGuide`); a standard value takes the unchanged code path.
public struct LiveTVGuideSourceOrder: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case provider, extra }

    /// Highest priority first. Always holds both sources.
    public var order: [Source]
    public var enabled: Set<Source>

    public init(order: [Source] = [.provider, .extra], enabled: Set<Source> = [.provider, .extra]) {
        self.order = order
        self.enabled = enabled
    }

    public static let standard = LiveTVGuideSourceOrder()
    public var isStandard: Bool { self == .standard }

    /// The sources a fetch asks, in order, without the ones turned off.
    public var steps: [Source] { order.filter(enabled.contains) }
}

/// The device-wide guide source order. Guide fetches and the saved-guide cache are shared by every profile of the device, so the
/// setting is too (it is not stored per profile like the lineup). Read once per guide fetch; never from a view body.
public final class LiveTVGuideSourceSettings: @unchecked Sendable {
    public static let shared = LiveTVGuideSourceSettings()
    static let key = "com.plozz.liveTV.guideSourceOrder"

    private let defaults: UserDefaults?
    private let lock = NSLock()
    private var value: LiveTVGuideSourceOrder

    /// `defaults` nil keeps the value in memory only (fixtures and tests).
    public init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        value = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(LiveTVGuideSourceOrder.self, from: $0) } ?? .standard
    }

    public var current: LiveTVGuideSourceOrder { lock.withLock { value } }

    /// Saves a new order; true when it differs from the one in force.
    @discardableResult
    public func update(_ order: LiveTVGuideSourceOrder) -> Bool {
        lock.withLock {
            guard order != value else { return false }
            value = order
            if order.isStandard { defaults?.removeObject(forKey: Self.key) }
            else if let data = try? JSONEncoder().encode(order) { defaults?.set(data, forKey: Self.key) }
            return true
        }
    }
}
