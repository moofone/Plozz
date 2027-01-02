import CoreModels
import CoreUI
import FeatureHome
import FeatureHomeCore
import FeatureSearch
import FeatureSearchCore
import os
import SwiftUI
import UIKit

/// The real Library grid over a large made-up library, timing itself while a remote scrolls it.
/// Run it with `tools/library-scroll-benchmark.py`; see `docs/performance-debugging.md`.
///
/// With `PLOZZ_BENCHMARK_SCREEN=search` it is the Search screen instead, showing that many results.
/// `filters` is Search with its filters and Ask AI above the results, which only newer versions have.
/// `PLOZZ_BENCHMARK_TITLES` sets the size (5,000). `--stall` blocks the main thread for 50 ms every
/// half second: a measurement that reports no dropped frames then is broken.
struct LibraryScrollBenchmark: View {
    @State private var model: LibraryBrowseViewModel?
    @State private var search: SearchViewModel?
    @State private var recorder = LibraryScrollRecorder()

    static let titleCount = ProcessInfo.processInfo.environment["PLOZZ_BENCHMARK_TITLES"].flatMap(Int.init) ?? 5_000

    private static let screen = ProcessInfo.processInfo.environment["PLOZZ_BENCHMARK_SCREEN"]

    var body: some View {
        NavigationStack {
            if let search {
                SearchView(viewModel: search, onSelect: { _ in })
            } else if let model {
                LibraryBrowseView(viewModel: model, title: Text(verbatim: "Benchmark"), onSelect: { _ in })
            } else {
                ProgressView()
            }
        }
        .environment(\.plozzMetrics, .standard)
        .environment(\.themePalette, .pureBlack)
        .environment(\.colorScheme, .dark)
        .task {
            guard model == nil, search == nil else { return }
            var settings = MetadataProviderSettingsStore().load()
            settings.preferOnlineArtwork = false
            MetadataProviderSettingsStore().save(settings)
            let artwork = await Task.detached(priority: .userInitiated) {
                LibraryScrollArtwork.prepare()
            }.value
            recorder.start(titles: Self.titleCount)
            let provider = LibraryScrollProvider(artwork: artwork, count: Self.titleCount)
            if Self.screen == "filters" {
                search = SearchScrollBenchmark.model(titles: (0..<Self.titleCount).map(provider.item))
                return
            }
            if Self.screen == "search" {
                let found = SearchViewModel(
                    accounts: [ResolvedAccount(account: Account(id: "benchmark", from: provider.session), provider: provider)],
                    limit: Self.titleCount
                )
                found.query = "title"
                search = found
                return
            }
            model = LibraryBrowseViewModel(
                provider: provider,
                containerID: "library", containerKind: .movie,
                defaults: UserDefaults(suiteName: UUID().uuidString)!,
                sourceAccountID: "benchmark", initialContentMode: .titles
            )
        }
    }
}

// MARK: - Artwork

/// A different file for every title, so each poster is read, decoded and drawn for the first time
/// when it comes on screen, as in a real library. The pictures behind them repeat.
private enum LibraryScrollArtwork {
    private static let pictures = 120

    static func prepare() -> URL {
        let files = FileManager.default
        let folder = URL.cachesDirectory.appending(path: "library-scroll-benchmark-1", directoryHint: .isDirectory)
        let sources = folder.appending(path: "pictures", directoryHint: .isDirectory)
        do {
            try files.createDirectory(at: sources, withIntermediateDirectories: true)
            for number in 0..<pictures {
                let picture = sources.appending(path: "\(number).jpg")
                guard !files.fileExists(atPath: picture.path) else { continue }
                try autoreleasepool { try draw(number).write(to: picture, options: .atomic) }
            }
        } catch {
            preconditionFailure("Benchmark artwork could not be written: \(error)")
        }
        return folder
    }

    /// Made when its page is asked for, so a library of any size starts at once.
    static func poster(_ index: Int, in folder: URL) -> URL {
        let poster = folder.appending(path: "poster-\(index).jpg")
        if !FileManager.default.fileExists(atPath: poster.path) {
            let picture = folder.appending(path: "pictures/\(index % pictures).jpg")
            do { try FileManager.default.linkItem(at: picture, to: poster) } catch CocoaError.fileWriteFileExists {
            } catch { preconditionFailure("Benchmark artwork could not be linked: \(error)") }
        }
        return poster
    }

    /// The size and detail of a real poster, so decoding costs what it does for one.
    private static func draw(_ number: Int) -> Data {
        var random = SplitMix(state: UInt64(number) &+ 1)
        let size = CGSize(width: 600, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            let hue = CGFloat(number % 24) / 24
            UIColor(hue: hue, saturation: 0.6, brightness: 0.45, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for _ in 0..<400 {
                let radius = CGFloat.random(in: 4...90, using: &random)
                UIColor(
                    hue: (hue + .random(in: -0.12...0.12, using: &random) + 1).truncatingRemainder(dividingBy: 1),
                    saturation: .random(in: 0.3...0.9, using: &random),
                    brightness: .random(in: 0.2...1, using: &random), alpha: 0.35
                ).setFill()
                context.cgContext.fillEllipse(in: CGRect(
                    x: .random(in: -40...600, using: &random), y: .random(in: -40...900, using: &random),
                    width: radius * 2, height: radius * 2
                ))
            }
            ("\(number)" as NSString).draw(at: CGPoint(x: 48, y: 620), withAttributes: [
                .font: UIFont.systemFont(ofSize: 190, weight: .heavy), .foregroundColor: UIColor.white
            ])
        }
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }
}

// MARK: - Library

private struct LibraryScrollProvider: MediaProvider, CapabilityReporting {
    let artwork: URL
    let count: Int
    let capabilities: ProviderCapability = [.video]
    let kind: ProviderKind = .jellyfin
    let session = UserSession(
        server: MediaServer(
            id: "benchmark", name: "Benchmark", baseURL: URL(string: "https://benchmark.test")!, provider: .jellyfin
        ),
        userID: "viewer", userName: "Viewer", deviceID: "benchmark", accessToken: "benchmark"
    )

    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        // About what a server on the same network takes.
        try await Task.sleep(for: .milliseconds(40))
        let end = min(count, page.startIndex + page.limit)
        return MediaPage(
            items: (min(page.startIndex, end)..<end).map(item), startIndex: page.startIndex, totalCount: count
        )
    }

    /// The mixture of marks a real library shows: progress bars, watched titles, episode counts.
    func item(_ index: Int) -> MediaItem {
        let isSeries = index % 4 == 3
        let isPlayed = index % 5 == 0
        let isStarted = !isPlayed && index % 7 == 0
        return MediaItem(
            id: "title-\(index)",
            title: index % 9 == 0
                ? String(format: "%05d The Remarkably Long Title of a Film", index) : String(format: "%05d Title", index),
            kind: isSeries ? .series : .movie, productionYear: 1_950 + index % 75, runtime: isSeries ? nil : 6_300,
            resumePosition: isStarted && !isSeries ? 2_000 : nil, playedPercentage: isStarted && !isSeries ? 32 : nil,
            unwatchedEpisodeCount: isSeries && !isPlayed ? 1 + index % 40 : nil, isPlayed: isPlayed,
            posterURL: LibraryScrollArtwork.poster(index, in: artwork), sourceAccountID: "benchmark"
        )
    }

    func letterIndex(
        in containerID: String, kind: MediaItemKind, sort: CoreModels.SortDescriptor
    ) async throws -> [LibraryLetterIndexEntry] {
        // A new letter every two rows at first, as in a small library. The last six share the rest.
        let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init), near = 20, step = 14
        return letters.enumerated().map { index, letter in
            let start = index < near ? index * step : near * step + (count - near * step) * (index - near) / 6
            return LibraryLetterIndexEntry(letter: letter, startIndex: min(start, count - 1))
        }
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { (0..<min(limit, count)).map(item) }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

// MARK: - Recording

/// What `library-scroll-benchmark.json` in the app's Caches holds. Times are seconds of system uptime.
private struct LibraryScrollRecording: Codable {
    struct Phase: Codable {
        let name: String
        let begin: Double
        var end: Double?
        var offsetAtBegin: Double
        var offsetAtEnd: Double?
        var footprintAtBegin: UInt64
        var footprintAtEnd: UInt64?
    }

    let titles: Int
    let device: String
    let system: String
    let refreshRate: Int
    let stalls: Bool
    var phases: [Phase] = []
    /// When focus moved.
    var moves: [Double] = []
    /// Every display-link callback, and the main thread's processor seconds up to it.
    var ticks: [Double] = []
    var processor: [Double] = []
    /// Processor seconds of the whole app, about once a second.
    var appProcessor: [[Double]] = []
}

/// Keeps numbers only while scrolling; the file is written once the test has finished.
@MainActor
private final class LibraryScrollRecorder {
    private var recording: LibraryScrollRecording?
    private var link: CADisplayLink?
    private var stall: Timer?
    private weak var scroll: UIScrollView?
    private var opening = true
    private let log = OSSignposter(subsystem: "com.plozz.library-scroll-benchmark", category: "benchmark")

    static var file: URL { URL.cachesDirectory.appending(path: "library-scroll-benchmark.json") }

    func start(titles: Int) {
        guard recording == nil else { return }
        try? FileManager.default.removeItem(at: Self.file)
        let stalls = ProcessInfo.processInfo.arguments.contains("--stall")
        var recording = LibraryScrollRecording(
            titles: titles, device: Self.machine, system: UIDevice.current.systemVersion,
            refreshRate: UIScreen.main.maximumFramesPerSecond, stalls: stalls
        )
        recording.ticks.reserveCapacity(60 * 600)
        recording.processor.reserveCapacity(60 * 600)
        self.recording = recording
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        NotificationCenter.default.addObserver(
            self, selector: #selector(focusMoved), name: UIFocusSystem.didUpdateNotification, object: nil
        )
        observe()
        mark(.open, .begin)
        if stalls {
            stall = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in Thread.sleep(forTimeInterval: 0.05) }
        }
    }

    private func observe() {
        LibraryScrollInbox.receive = { [weak self] name in self?.receive(name) }
        let names = LibraryScrollBenchmarkPhase.allCases.flatMap { phase in
            LibraryScrollBenchmarkPhase.Edge.allCases.map(phase.notification)
        } + [LibraryScrollBenchmarkPhase.finished]
        for name in names {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), nil,
                { _, _, name, _, _ in
                    guard let name = name?.rawValue as String? else { return }
                    MainActor.assumeIsolated { LibraryScrollInbox.receive?(name) }
                },
                name as CFString, nil, .deliverImmediately
            )
        }
    }

    private func receive(_ name: String) {
        guard name != LibraryScrollBenchmarkPhase.finished else { return finish() }
        let parts = name.dropFirst(LibraryScrollBenchmarkPhase.prefix.count).split(separator: ".").map(String.init)
        guard parts.count == 2, let phase = LibraryScrollBenchmarkPhase(rawValue: parts[0]),
              let edge = LibraryScrollBenchmarkPhase.Edge(rawValue: parts[1]) else { return }
        mark(phase, edge)
    }

    private func mark(_ phase: LibraryScrollBenchmarkPhase, _ edge: LibraryScrollBenchmarkPhase.Edge) {
        let now = CACurrentMediaTime()
        // Ties the app's clock to the one in a trace recorded at the same time.
        log.emitEvent("clock", "uptime=\(now, privacy: .public) phase=\(phase.rawValue, privacy: .public) edge=\(edge.rawValue, privacy: .public)")
        let offset = scrollView?.contentOffset.y ?? -1
        if edge == .begin {
            recording?.phases.append(.init(
                name: phase.rawValue, begin: now, offsetAtBegin: offset, footprintAtBegin: Self.footprint
            ))
        } else if let last = recording?.phases.indices.last, recording?.phases[last].name == phase.rawValue {
            recording?.phases[last].end = now
            recording?.phases[last].offsetAtEnd = offset
            recording?.phases[last].footprintAtEnd = Self.footprint
        }
    }

    @objc private func focusMoved() { recording?.moves.append(CACurrentMediaTime()) }

    @objc private func tick(_ link: CADisplayLink) {
        recording?.ticks.append(link.timestamp)
        recording?.processor.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9)
        // Search's older screen is not a collection view; its scroll view arrives with the results.
        if opening, let scrollView, (scrollView as? UICollectionView)?.visibleCells.isEmpty != true {
            opening = false
            mark(.open, .end)
        }
        if link.timestamp - (recording?.appProcessor.last?[0] ?? 0) > 1 {
            recording?.appProcessor.append(
                [link.timestamp, Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9]
            )
        }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        stall?.invalidate()
        guard let recording else { return }
        do {
            try JSONEncoder().encode(recording).write(to: Self.file, options: .atomic)
            // The simulator's copy is read from here; a device's with devicectl.
            print("PLZBENCH wrote \(Self.file.path)")
        } catch {
            print("PLZBENCH failed \(error)")
        }
    }

    private var scrollView: UIScrollView? {
        if let scroll, scroll.window != nil { return scroll }
        func find(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height * 2 { return scroll }
            for child in view.subviews { if let found = find(in: child) { return found } }
            return nil
        }
        scroll = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first.flatMap(find)
        return scroll
    }

    private static var footprint: UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private static var machine: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// A Darwin notification's callback carries no object, so it finds the recorder here.
@MainActor
private enum LibraryScrollInbox {
    static var receive: ((String) -> Void)?
}
