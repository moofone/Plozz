import Foundation
import CoreModels
import CoreSecureStore
import FeatureLiveTVCore
import MetadataKit

/// Connects Live TV channel logos to the app's TMDB access.
public enum LiveTVChannelLogoRuntime {
    /// Live TV reads the same access as the rest of the app on every use: the bundled token
    /// or proxy, or the household key the user entered in Settings. With neither, TMDB is off.
    public static func configure() {
        LiveTVChannelLogoService.configureShared { MetadataAccessRuntime.currentConfig().tmdb }
    }
}

import FeatureSyncCloud

extension LiveTVChannelLogoRuntime {
    /// The household-wide iCloud channel for channel logo choices. It runs on the app's one sync
    /// engine, so it follows the device's iCloud Sync setting; with sync off the choices stay local.
    /// `publish` is called after each local change so the engine can upload it.
    public static func syncChannel(
        stateFileURL: URL, store: LiveTVChannelLogoStore = LiveTVChannelLogoService.shared.store,
        publish: @escaping @Sendable () -> Void
    ) -> CloudConfigSyncService.ChannelConfiguration {
        store.onLocalChange = publish
        return .init(
            schema: .liveTVLogosV1, stateFileURL: stateFileURL,
            captureRecords: { fallback in LiveTVChannelLogoSync.capture(store) ?? fallback },
            applyRecords: { changes in LiveTVChannelLogoSync.apply(changes, to: store) },
            isHydrated: { store.isLoaded },
            applySnapshot: { snapshot in LiveTVChannelLogoSync.apply(snapshot.changes, to: store) }
        )
    }
}
