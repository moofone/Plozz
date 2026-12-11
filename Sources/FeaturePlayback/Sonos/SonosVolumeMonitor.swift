import CoreModels
import CoreNetworking
import Foundation

/// Players with a running Sonos session show their own toast (above the transport, with Night). While one is running the
/// app-wide monitor stays quiet so the volume never shows twice.
@MainActor
enum SonosPlaybackActivity {
    static var runningSessions = 0
}

/// Shows the volume toast anywhere in the app once the chosen room is found, not only during playback. It reads the
/// speaker and never writes to it. The remote's volume buttons never reach the app, so the toast follows the speaker.
@MainActor
enum SonosVolumeMonitor {
    /// Runs until cancelled. `present` receives the session to draw, or nil when there is none.
    static func run(
        store: any SonosSoundProfilesStoring = SonosSoundProfilesStore(namespace: nil),
        discovery: any SonosDiscovering = SonosClient(),
        controller: any SonosControlling = SonosClient(),
        interval: Duration = .milliseconds(250),
        retry: Duration = .seconds(20),
        present: @MainActor (SonosPlaybackSession?) -> Void
    ) async {
        var session: SonosPlaybackSession?
        defer { present(nil) }
        while !Task.isCancelled {
            let profiles = store.load()
            guard let roomID = profiles.selectedPlayerID, profiles.showVolumeOnScreen else {
                if session != nil { session = nil; present(nil) }
                try? await Task.sleep(for: .seconds(5))
                continue
            }
            if session?.player.id != roomID || session?.isReachable == false {
                session = await connect(roomID: roomID, discovery: discovery, controller: controller)
                session?.showsFormat = profiles.formatLabelMode != .never
                present(session)
                guard session != nil else {
                    try? await Task.sleep(for: retry)
                    continue
                }
            }
            await session?.poll(announce: SonosPlaybackActivity.runningSessions == 0)
            try? await Task.sleep(for: interval)
        }
    }

    private static func connect(
        roomID: String, discovery: any SonosDiscovering, controller: any SonosControlling
    ) async -> SonosPlaybackSession? {
        guard let players = try? await discovery.discover(timeout: .seconds(4)),
              let player = players.first(where: { $0.id == roomID }) else {
            PlozzLog.playback.debug("Sonos room not found for the volume toast; trying again later.")
            return nil
        }
        let session = SonosPlaybackSession(player: player, controller: controller)
        // The first read is the baseline: no toast for the level the speaker already had.
        await session.refresh(announce: false)
        return session
    }
}

#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

private struct SonosVolumeOverlayModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: SonosPlaybackSession?

    func body(content: Content) -> some View {
        content
            .overlay {
                if let session {
                    SonosToastHost(session: session, transportVisible: false)
                }
            }
            .task(id: scenePhase == .active) {
                guard scenePhase == .active else { return }
                await SonosVolumeMonitor.run { session = $0 }
            }
    }
}

public extension View {
    /// The Sonos volume toast for the whole app (see `SonosVolumeMonitor`). Attach once, at the window's root.
    func sonosVolumeOverlay() -> some View {
        modifier(SonosVolumeOverlayModifier())
    }
}
#endif
