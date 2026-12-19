import Foundation

/// One-time cleanup of data left behind by the removed "better version" (Radarr/Sonarr
/// upgrade) feature: its Keychain credentials and its profile-scoped resume handoffs.
///
/// Deliberately narrow: only the retired Keychain service and the retired
/// `UserDefaults` key family are touched, nothing else.
public enum RemovedBetterVersionCleanup {
    /// Keychain service that held the Radarr/Sonarr credentials (per-user partition).
    public static let keychainService = "com.plozz.app.arr-upgrades"
    /// Base of the retired resume-handoff keys (`<base>` and `<base>.<profileID>`).
    public static let resumeKeyBase = "com.plozz.betterVersionResumeHandoff"
    /// Marks a completed cleanup so it runs once.
    public static let completionKey = "com.plozz.removedBetterVersionCleanup.v1"

    /// Removes the retired data once. The completion flag is only set when the
    /// Keychain removal succeeded, so a failure is retried on the next launch.
    /// - Returns: `true` when the cleanup ran to completion on this call.
    @discardableResult
    public static func runOnce(
        defaults: UserDefaults = .standard,
        removeKeychainItems: () throws -> Void = defaultRemoveKeychainItems
    ) -> Bool {
        guard !defaults.bool(forKey: completionKey) else { return false }
        for key in defaults.dictionaryRepresentation().keys
        where key == resumeKeyBase || key.hasPrefix(resumeKeyBase + ".") {
            defaults.removeObject(forKey: key)
        }
        do {
            try removeKeychainItems()
        } catch {
            return false
        }
        defaults.set(true, forKey: completionKey)
        return true
    }

    public static func defaultRemoveKeychainItems() throws {
        #if canImport(Security)
        try KeychainStore(service: keychainService, userIndependent: false).removeAll()
        #endif
    }
}
