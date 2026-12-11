import AppIntents
import SwiftUI
import UIKit
import AppShell
import AppRuntime
import CoreModels
import CoreUI
import FeatureSettings
import TopShelfKit
#if DEBUG
import FeaturePlayback
#endif

/// Plozz — an open-source tvOS client for Jellyfin, Emby, Plex, and media shares.
@main
struct PlozzApp: App {
    @State private var launchProfiles: ProfilesModel?
    @State private var shell = LazyViewState<AppState>()
    #if DEBUG
    @State private var showsSubtitleFileMatchPreview = SubtitleFileMatchPreview.isRequested()
    #endif

    init() {
        // First, so the launch is timed from the earliest point Plozz runs (see `LaunchDiagnostics`).
        LaunchDiagnostics.shared.begin(
            build: AppInfo.build, prewarmed: ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
        )
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { _ in LaunchDiagnostics.shared.noteBackground() }
        if !TopShelfSettingsModel.shared.settings.isEnabled { TopShelfPublisher.revoke() }
        _ = AppInstallation.current
        let profiles = SyncSetupLaunchPreparation.prepareProfiles()
        _launchProfiles = State(initialValue: profiles)
        LaunchDiagnostics.shared.mark(.launchPrepared)
        if profiles == nil { LaunchDiagnostics.shared.finish(screen: .setupUnavailable) }
        ProcessSignalPolicy.ignoreBrokenPipe()
        URLCache.shared = URLCache(
            memoryCapacity: 64 * 1024 * 1024,   // 64 MB in memory
            diskCapacity: 512 * 1024 * 1024,    // 512 MB on disk
            directory: nil
        )
        MainActor.assumeIsolated {
            MainThreadStallProbe.startIfRequested()
            LiveTVSiriPhrases.install()
        }
        // At process start, not behind any view. The hero-artwork trace latches so
        // it survives a relaunch, and the switch that turns it back off therefore
        // has to run somewhere that always runs — a tab-change hook does not, when
        // the app opens on the profile picker and never reaches the tabs.
        HeroArtDiagnostics.armLatchIfTracing()
    }

    var body: some Scene {
        WindowGroup {
            // tvOS has no per-app language control in Settings.app, so this is the
            // only way a household can run Plozz in a language other than the
            // device's. See CoreUI.AppLanguageScope.
            AppLanguageScope {
                if !ReleaseChannelLaunch.shared.isReady {
                    ProgressView()
                } else if let launchProfiles {
                    #if DEBUG
                    if showsSubtitleFileMatchPreview {
                        SubtitleFileMatchPreview {
                            showsSubtitleFileMatchPreview = false
                        }
                    } else {
                        RootView(appState: shell.value { AppState(profilesModel: launchProfiles) })
                    }
                    #else
                    RootView(appState: shell.value { AppState(profilesModel: launchProfiles) })
                    #endif
                } else {
                    ICloudSetupUnavailableView {
                        launchProfiles = SyncSetupLaunchPreparation.prepareProfiles()
                    }
                }
            }
            // Back must never quit the app just because focus hasn't settled —
            // see `TVBackButtonGuard`.
            .tvBackButtonGuard()
            .environment(SearchPlozzIntent.inbox)
            .plozzBrandScope()
            .diagnosticRecordingStatus()
            .sonosVolumeOverlay()
        }
    }
}

struct SearchPlozzIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search Plozz"
    static let searchScopes: [StringSearchScope] = [.general, .movies, .tv]
    @MainActor static let inbox = TVSearchIntentInbox()

    @Parameter(title: "Search")
    var criteria: StringSearchCriteria

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.inbox.submit(criteria.term)
        return .result()
    }
}
