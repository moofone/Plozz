import SwiftUI
import CoreModels
import CoreUI
@testable import FeatureHome
import FeatureHomeCore

/// Renders the detail hero of an IPTV movie with the round "Request a better version"
/// button in each state, or the "Request a better version" sheet, for screenshot review.
/// The state comes from the file at `PLOZZ_IPTV_SEERR_FIXTURE_STATE_FILE`
/// (default `/tmp/plozz-iptv-seerr-fixture-state`):
/// request, requested, awaiting, downloading (the hero button), or
/// sheet-below, sheet-meets, sheet-unknown, sheet-scanning (the sheet).
struct IPTVSeerrFixture: View {
    static var isRequested: Bool { requestedState != nil || sheetState != nil }

    private static var rawState: String? {
        let path = ProcessInfo.processInfo.environment["PLOZZ_IPTV_SEERR_FIXTURE_STATE_FILE"]
            ?? "/tmp/plozz-iptv-seerr-fixture-state"
        return (try? String(contentsOfFile: path, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The sheet state ("below", "meets", "unknown", "scanning"), when the file names one.
    private static var sheetState: String? {
        guard let raw = rawState, raw.hasPrefix("sheet-") else { return nil }
        let state = String(raw.dropFirst("sheet-".count))
        return ["below", "meets", "unknown", "scanning"].contains(state) ? state : nil
    }

    private static var requestedState: IPTVSeerrRequestState.Presentation? {
        guard let raw = rawState else { return nil }
        switch raw {
        case "request": return .request
        case "requested": return .requested(awaitingRelease: false)
        case "awaiting": return .requested(awaitingRelease: true)
        case "downloading": return .downloading(progress: 0.42)
        default: return nil
        }
    }

    @State private var trailer = HeroTrailerController()
    @State private var background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())

    @State private var sheetModel = IPTVSeerrFixture.makeSheetModel()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let sheetModel {
                IPTVBetterVersionSheet(model: sheetModel, onRequest: {}, onClose: {})
            } else {
                hero
            }
        }
    }

    private var hero: some View {
        ZStack {
            DetailHeroView(
                item: Self.movie, spoilerSettings: .default, playTitle: "Play", onPlay: {},
                iptvSeerr: Self.requestedState, onIPTVSeerrRequest: { _ in }
            )
            .environment(trailer)
            .environment(background)
        }
    }

    /// Fake lookups: Seerr answers "not requested"; the stream probe answers per state
    /// (`scanning` never finishes, `unknown` finds nothing, the others state real facts).
    private static func makeSheetModel() -> IPTVBetterVersionModel? {
        guard let state = sheetState else { return nil }
        var item = movie
        let probe: IPTVBetterVersionModel.StreamProbe
        switch state {
        case "below":
            item.mediaInfo = MediaSourceMetadata(
                video: MediaSourceMetadata.VideoStream(codec: "h264", width: 1920, height: 1080, videoRangeType: "SDR"),
                audio: MediaSourceMetadata.AudioStream(codec: "aac", channels: 2)
            )
            probe = { _ in nil }
        case "meets":
            item.mediaInfo = MediaSourceMetadata(
                video: MediaSourceMetadata.VideoStream(codec: "hevc", width: 3840, height: 2160, videoRangeType: "HDR10"),
                audio: MediaSourceMetadata.AudioStream(codec: "truehd", profile: "Dolby Atmos", channels: 8)
            )
            probe = { _ in nil }
        case "scanning":
            probe = { _ in
                try? await Task.sleep(for: .seconds(3_600))
                return nil
            }
        default:
            probe = { _ in nil }
        }
        return IPTVBetterVersionModel(
            item: item, seerrSubject: item,
            lookupAvailability: { _ in MediaRequestAvailability(status: .unknown) },
            probeStream: probe, isAllowed: { true }, deadline: .seconds(3_600)
        )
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
