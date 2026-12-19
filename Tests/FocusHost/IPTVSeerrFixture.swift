import SwiftUI
import CoreModels
import CoreUI
@testable import FeatureHome
import FeatureHomeCore

/// Renders the detail hero of an IPTV movie with the round "Request in Seerr"
/// button in each state, for screenshot review. The state comes from the file at
/// `PLOZZ_IPTV_SEERR_FIXTURE_STATE_FILE` (default `/tmp/plozz-iptv-seerr-fixture-state`):
/// request, requested, awaiting, downloading.
struct IPTVSeerrFixture: View {
    static var isRequested: Bool { requestedState != nil }

    private static var requestedState: IPTVSeerrRequestState.Presentation? {
        let path = ProcessInfo.processInfo.environment["PLOZZ_IPTV_SEERR_FIXTURE_STATE_FILE"]
            ?? "/tmp/plozz-iptv-seerr-fixture-state"
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "request": return .request
        case "requested": return .requested(awaitingRelease: false)
        case "awaiting": return .requested(awaitingRelease: true)
        case "downloading": return .downloading(progress: 0.42)
        default: return nil
        }
    }

    @State private var trailer = HeroTrailerController()
    @State private var background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            DetailHeroView(
                item: Self.movie, spoilerSettings: .default, playTitle: "Play", onPlay: {},
                iptvSeerr: Self.requestedState, onIPTVSeerrRequest: {}
            )
            .environment(trailer)
            .environment(background)
        }
    }

    private static let assets = ProcessInfo.processInfo.environment["PLOZZ_BV_ASSETS"]
        ?? "/Users/greg/dev/git/wt/Plozz/_designs/assets"

    private static func asset(_ name: String) -> URL { URL(fileURLWithPath: assets).appendingPathComponent(name) }

    static let movie: MediaItem = {
        var item = MediaItem(id: "iptv-dune2", title: "Dune: Part Two", kind: .movie, providerIDs: ["tmdb": "693134"])
        item.overview = "Follow the mythic journey of Paul Atreides as he unites with Chani and the Fremen while on a path of revenge against the conspirators who destroyed his family."
        item.productionYear = 2024
        item.runtime = 167 * 60
        item.genres = ["Science Fiction", "Adventure"]
        item.backdropURL = asset("dune2-backdrop.jpg")
        item.logoURL = asset("dune2-logo.png")
        item.posterURL = asset("dune2-poster.jpg")
        return item
    }()
}
