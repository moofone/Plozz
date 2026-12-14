import CoreModels
import CoreSecureStore
import Foundation
import MetadataKit
import os

/// The one place the app composes its TMDB access: the bundled token or proxy, overridden by the
/// household key the user entered in Settings. Every runtime reads it through here.
public enum MetadataAccessRuntime {
    private struct CachedHouseholdToken: Sendable {
        var revision: UInt64
        var token: String?
    }

    private static let cachedToken = OSAllocatedUnfairLock<CachedHouseholdToken?>(initialState: nil)

    /// Returns the active metadata config using an in-memory cache of the household Keychain token
    /// keyed by `TMDBUserKeyStore.mutationRevision`, so saving/removing a key in Settings takes
    /// effect immediately without issuing repeated synchronous Keychain IPC calls on the main thread.
    public static func currentConfig() -> MetadataProviderConfig {
        let revision = TMDBUserKeyStore.mutationRevision
        if let cached = cachedToken.withLock({ $0 }), cached.revision == revision {
            return MetadataProviderConfig.resolved().withUserToken(cached.token)
        }
        let token = householdKeyStore.load()
        cachedToken.withLock { box in
            if TMDBUserKeyStore.mutationRevision == revision {
                box = CachedHouseholdToken(revision: revision, token: token)
            }
        }
        return MetadataProviderConfig.resolved().withUserToken(token)
    }

    static func currentConfig(base: MetadataProviderConfig, keyStore: TMDBUserKeyStore) -> MetadataProviderConfig {
        base.withUserToken(keyStore.load())
    }

    private static var householdKeyStore: TMDBUserKeyStore {
        TMDBUserKeyStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
    }
}
