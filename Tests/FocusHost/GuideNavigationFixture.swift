import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
@testable import FeatureLiveTV

struct GuideNavigationFixture: View {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let fixtureWidth: CGFloat = 1_680
    private static let longProgrammeRow = 2
    private let showsLongProgramme: Bool
    @State private var model: LiveTVPrototypeModel
    @State private var imports = LiveTVPrototypeImportModel()
    @State private var selectedID: String? = "channel-0"
    @State private var selectedRow: LiveTVGuideRowID? = .init(channelID: "channel-0")
    @State private var focusedProgram: LiveTVPrototypeProgram?
    @State private var hasFocus = false
    @State private var railActive = false
    @State private var restoring = true
    @State private var guideOffset: TimeInterval = 0
    @State private var timeAnchor = Self.now
    @State private var timelineOffset: CGFloat = 0
    @State private var nowRequest = 0

    init(showsLongProgramme: Bool = false) {
        self.showsLongProgramme = showsLongProgramme
        _model = State(initialValue: Self.makeModel(showsLongProgramme: showsLongProgramme))
    }

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Button("Now") { nowRequest += 1 }
                    .accessibilityIdentifier("guide-now")
                Spacer()
                Text(focusedProgram?.title ?? selectedID ?? "No focus")
                    .accessibilityIdentifier("guide-focus-probe")
                if showsLongProgramme {
                    // The owner gets the shared timeline offset after scrolling settles.
                    // Don't add a SwiftUI dependency on each animation frame.
                    let width = Self.fixtureWidth - PrototypeLayout.guideInset - PrototypeLayout.guideTrailingInset
                    let viewport = Int(PrototypeLayout.timelineWidth(for: width).rounded())
                    Text(verbatim: "\(Int(timelineOffset.rounded())) / \(viewport)")
                        .monospacedDigit()
                        .accessibilityIdentifier("guide-offset-probe")
                }
            }
            .focusSection()
            PrototypeBrowser(
                model: model, imports: imports,
                selectedID: $selectedID, selectedRowID: $selectedRow,
                railActive: $railActive, focusedProgram: $focusedProgram, hasFocus: $hasFocus,
                topRequest: 0, nowRequest: nowRequest,
                guideOffset: $guideOffset, timeAnchor: $timeAnchor, timelineOffset: $timelineOffset,
                restoreFocusRequest: 1, isPresented: true, isRestoringFocus: restoring,
                restoresPlaybackFocus: true, watchOrigin: .init(channelID: "channel-0"),
                focusRestored: { _ in restoring = false },
                tune: { _ in }, details: { _ in }, openControls: {}, openSources: {},
                openGuideTime: {}, openToolbar: {}, isLoading: false, loadFailed: false, reload: {}
            )
        }
        .frame(width: Self.fixtureWidth, height: 840)
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
    }

    private static func makeModel(showsLongProgramme: Bool) -> LiveTVPrototypeModel {
        let channels = (0..<8).map { index in
            LiveTVPrototypeChannel(
                id: "channel-\(index)", number: index, name: "Channel \(index)", category: "Plozz",
                symbol: "tv", accent: index % 6, source: .plozz, tagline: ""
            )
        }
        let model = LiveTVPrototypeModel(now: now, channels: channels)
        var programs: [LiveTVPrototypeProgram] = []
        for row in 0..<7 {
            let currentEnd: TimeInterval = !showsLongProgramme && (row == 0 || row == 4) ? 7_200 : 600
            programs.append(
                LiveTVPrototypeProgram(
                    id: "current-\(row)", channelID: channels[row].id, title: "Current \(row)", subtitle: "",
                    start: now.addingTimeInterval(-300), end: now.addingTimeInterval(currentEnd)
                )
            )
            // In the horizontal variant, row 2 has one 4.5-hour programme
            // (2.25 viewports), then a half-hour listing. All other rows use
            // half-hour listings with a short final slot at the six-hour seam.
            let boundaries: [TimeInterval]
            if showsLongProgramme {
                let firstNormal = row == longProgrammeRow ? currentEnd + 16_200 : currentEnd
                boundaries = (row == longProgrammeRow ? [currentEnd] : [])
                    + Array(stride(from: firstNormal, to: 21_600, by: 1_800)) + [21_600]
            } else {
                boundaries = [currentEnd, currentEnd + 1_800, currentEnd + 3_600, 21_600]
            }
            for index in 0..<(boundaries.count - 1) {
                programs.append(LiveTVPrototypeProgram(
                    id: "future-\(row)-\(index)", channelID: channels[row].id,
                    title: "Future \(row).\(index + 1)", subtitle: "",
                    start: now.addingTimeInterval(boundaries[index]),
                    end: now.addingTimeInterval(boundaries[index + 1])
                ))
            }
            // Hourly listings past the guide's first six hours.
            for hour in 0..<42 {
                programs.append(LiveTVPrototypeProgram(
                    id: "later-\(row)-\(hour)", channelID: channels[row].id,
                    title: "Later \(row).\(hour + 1)", subtitle: "",
                    start: now.addingTimeInterval(21_600 + Double(hour) * 3_600),
                    end: now.addingTimeInterval(21_600 + Double(hour + 1) * 3_600)
                ))
            }
        }
        do { try model.replacePrograms(programs) }
        catch { preconditionFailure("Invalid guide fixture: \(error)") }
        return model
    }
}
