#if DEBUG && os(iOS)
import AVFoundation
import FeatureLiveTVCore
import QuartzCore
import SwiftUI
import UIKit

/// The touch counterpart of the tvOS FocusHost guide-travel probe (`LargeNativeNavigationFixture.GuideTravelProbe`): the same
/// fixture (240 channels × 48 programmes, the bundled `live-continuity.mp4` playing as the preview), the same route (rows 1–12,
/// then 11–0, a 120 ms dwell after each), six passes and the same `CADisplayLink` record, so both platforms are judged the same
/// way (`tools/guide-travel-summary.py`).
///
/// Each pass has three phases, each with a 120 ms dwell after every move:
/// - `travel` is the tvOS route with touch's Select in place of focus: the row is revealed if needed and its first visible
///   programme selected through the glass row's tap path, without starting a preview (as focus travel does not tune). After
///   every dwell the probe checks that the selection landed on that programme's control.
/// - `fling` is two hard flings down the list and two back up: 6,000 pt/s, slowing as UIKit's normal deceleration does,
///   one offset per display frame through the list's scroll path. In a lineup of 1,500 rows or more each pass starts further
///   down, so it meets rows no pass has drawn (as a fling through a large lineup does); the 240-row fixture repeats its rows.
/// - `pan` drags the timeline 600 pt right twice and back at 1,000 pt/s, one offset per frame, through the same path as a
///   finger's horizontal drag.
/// In the presentation host every phase also checks the same ready player layer, local MP4 item and an advancing media clock.
/// In the app (`defaults write com.thatcube.Plozz GuideTravelProbe -bool YES`) it runs on the real guide once it appears,
/// without the video checks.
@MainActor
public final class GuideTravelProbe: NSObject {
    private var stamps = [Double]()
    /// The main thread's CPU time at each tick (`CLOCK_THREAD_CPUTIME_ID`): each frame's work without the waits a loaded
    /// host adds, so a frame's own cost can be told from preemption.
    private var cpuStamps = [UInt64]()
    /// The presentation host's fixture: 240 rows and the bundled local video, which every phase checks.
    private let fixture: Bool

    public init(fixture: Bool = true) {
        self.fixture = fixture
    }

    /// The app: runs once on the first guide that appears, when the `GuideTravelProbe` default is set.
    private static var startedInApp = false
    static func startInAppIfRequested() {
        guard !startedInApp, UserDefaults.standard.bool(forKey: "GuideTravelProbe") else { return }
        startedInApp = true
        Task { @MainActor in await GuideTravelProbe(fixture: false).run() }
    }

    /// A move the display link makes one step of per frame (`drive`). Plain values applied to the concrete collection
    /// view: an escaping step closure capturing the timeline-dragging existential was over-released in the optimized
    /// presentation host (it crashed at the start of the pan phase; -Onone and ASan builds ran clean).
    private enum FrameMotion {
        /// From `from` at `velocity` pt/s, decelerating with `tau` for `duration` s, clamped to `0...maximum`.
        case fling(from: CGFloat, velocity: CGFloat, tau: Double, duration: Double, maximum: CGFloat)
        /// The timeline from `from` to `to` over `duration` s.
        case drag(from: CGFloat, to: CGFloat, duration: Double)
    }
    private var frameMotion: FrameMotion?
    private weak var frameView: UICollectionView?
    private var frameStart: CFTimeInterval = 0
    private var frameDone: CheckedContinuation<Void, Never>?

    @objc private func tick(_ link: CADisplayLink) {
        stamps.append(link.timestamp)
        cpuStamps.append(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))
        guard let motion = frameMotion else { return }
        if frameStart == 0 { frameStart = link.timestamp }
        if step(motion, at: link.timestamp - frameStart) {
            frameMotion = nil
            frameView = nil
            let done = frameDone
            frameDone = nil
            done?.resume()
        }
    }

    /// Applies `motion` at `t` seconds since its first frame; returns whether it is done.
    private func step(_ motion: FrameMotion, at t: CFTimeInterval) -> Bool {
        guard let view = frameView else { return true }
        switch motion {
        case let .fling(from, velocity, tau, duration, maximum):
            let y = from + velocity * tau * (1 - exp(-min(t, duration) / tau))
            let clamped = min(maximum, max(0, y))
            view.contentOffset = CGPoint(x: view.contentOffset.x, y: clamped)
            return t >= duration || clamped != y
        case let .drag(from, to, duration):
            let progress = min(1, t / duration)
            (view as? any GuideTimelineDragging)?.dragTimeline(toX: from + (to - from) * progress)
            return progress >= 1
        }
    }

    private func drive(_ motion: FrameMotion, on view: UICollectionView) async {
        await withCheckedContinuation { continuation in
            frameDone = continuation
            frameStart = 0
            frameView = view
            frameMotion = motion
        }
    }

    private func report(_ message: String) {
        FileHandle.standardOutput.write(Data("GUIDE_TRAVEL \(message)\n".utf8))
    }

    private func cpuSeconds() -> Double {
        var resources = rusage()
        precondition(getrusage(RUSAGE_SELF, &resources) == 0)
        return Double(resources.ru_utime.tv_sec + resources.ru_stime.tv_sec)
            + Double(resources.ru_utime.tv_usec + resources.ru_stime.tv_usec) / 1e6
    }

    private func views(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(views) }

    /// The row's first programme on screen (past the channel plate), as `program(in:)` picks it on tvOS.
    private func program(in cell: UICollectionViewCell, of collection: UICollectionView)
        -> (cell: PrototypeGuideGlassCell, target: LiveTVGuideFocusTarget)? {
        var first: (cell: PrototypeGuideGlassCell, target: LiveTVGuideFocusTarget, x: CGFloat)?
        for case let control as PrototypeGuideGlassCell in views(cell.contentView) {
            guard !control.isHidden, control.window != nil, let target = control.target else { continue }
            if case .channel = target { continue }
            let frame = control.convert(control.bounds, to: collection)
            guard collection.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) || collection.bounds.contains(
                CGPoint(x: max(frame.minX, collection.bounds.minX) + 1, y: frame.midY)),
                frame.minX > collection.bounds.minX + 80, frame.height > 20,
                first == nil || frame.minX < first!.x else { continue }
            first = (control, target, frame.minX)
        }
        return first.map { ($0.cell, $0.target) }
    }

    private func target(_ row: Int, in collection: UICollectionView)
        -> (cell: PrototypeGuideGlassCell, target: LiveTVGuideFocusTarget)? {
        let path = IndexPath(item: row, section: 0)
        if let frame = collection.layoutAttributesForItem(at: path)?.frame,
           !collection.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) {
            collection.scrollToItem(at: path, at: [], animated: false)
            collection.layoutIfNeeded()
        }
        return collection.cellForItem(at: path).flatMap { program(in: $0, of: collection) }
    }

    private func video(_ layer: CALayer) -> AVPlayerLayer? {
        if let layer = layer as? AVPlayerLayer, layer.isReadyForDisplay, layer.player?.rate == 1 { return layer }
        for child in layer.sublayers ?? [] {
            if let result = video(child) { return result }
        }
        return nil
    }

    /// UIKit's normal deceleration (0.998 per millisecond) as a time constant, in seconds.
    private static let decelerationTau = -1 / (1_000 * log(0.998))

    /// A finger's fling: from `velocity` (pt/s, positive is down), slowing as UIKit's normal deceleration until under
    /// 100 pt/s, one offset per frame. Returns where it rests (clamped to the content, where a fling stops early).
    private func fling(_ collection: UICollectionView, velocity: CGFloat) async -> CGFloat {
        let tau = Self.decelerationTau
        let from = collection.contentOffset.y
        let maximum = max(0, collection.contentSize.height - collection.bounds.height)
        let duration = tau * log(abs(velocity) / 100)
        let to = min(maximum, max(0, from + velocity * tau * (1 - exp(-duration / tau))))
        await drive(.fling(from: from, velocity: velocity, tau: tau, duration: duration, maximum: maximum), on: collection)
        return to
    }

    /// A finger's horizontal drag: `distance` points over `duration`, one offset per display frame.
    private func drag(_ collection: UICollectionView, by distance: CGFloat, over duration: Double) async {
        guard let list = collection as? any GuideTimelineDragging else { return }
        let range = list.timelineDragRange
        let from = list.timelineDragX
        let to = min(range.upperBound, max(range.lowerBound, from + distance))
        await drive(.drag(from: from, to: to, duration: duration), on: collection)
    }

    public func run() async {
        do {
            try await Task.sleep(for: .seconds(3))
            guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow) else {
                report("FAIL window"); return
            }
            var collection: UICollectionView?
            for _ in 0..<100 {
                collection = views(window).compactMap({ $0 as? UICollectionView }).first(where: {
                    $0.numberOfSections == 1 && $0.numberOfItems(inSection: 0) >= (fixture ? 240 : 40)
                })
                if collection != nil { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let collection else {
                report("FAIL guide collections=\(views(window).compactMap { ($0 as? UICollectionView)?.numberOfSections })")
                return
            }
            report("setup rows=\(collection.numberOfItems(inSection: 0)) visible=\(collection.indexPathsForVisibleItems.count) "
                + "size=\(Int(collection.bounds.width))x\(Int(collection.bounds.height))")
            guard let initial = target(0, in: collection), let initialRow = initial.cell.row else {
                report("FAIL entry visible=\(collection.indexPathsForVisibleItems)"); return
            }
            // Touch starts the preview with a tap (tvOS: the focused channel's auto preview).
            var layer = video(window.layer)
            if layer == nil { initialRow.touchActivate(initial.target) }
            for _ in 0..<100 where layer == nil && fixture {
                try await Task.sleep(for: .milliseconds(100))
                layer = video(window.layer)
            }
            let player = layer?.player
            let item = player?.currentItem
            if fixture {
                guard let url = (item?.asset as? AVURLAsset)?.url, url.isFileURL,
                      url.lastPathComponent == "live-continuity.mp4" else {
                    report("FAIL local video"); return
                }
            } else {
                // The app's preview: give the tapped channel's stream time to start.
                try await Task.sleep(for: .seconds(5))
            }
            func mediaTime() -> Double { player?.currentTime().seconds ?? 0 }
            func playing(since mediaStart: Double, elapsed: Double) -> (Bool, Double) {
                guard fixture, let layer, let player else { return (stamps.count > 2, 0) }
                let advance = player.currentTime().seconds - mediaStart
                return (layer.isReadyForDisplay && layer.player === player && player.currentItem === item
                        && advance > elapsed * 0.8 && stamps.count > 2, advance)
            }
            let route = Array(1...12) + Array((0..<12).reversed())
            let last = collection.numberOfItems(inSection: 0) - 1
            /// Where a pass's flings start: further down each pass in a large lineup, so they meet rows not drawn before.
            func flingBase(_ rep: Int) -> Int { last >= 1_500 ? min(rep * 300, last - 300) : 0 }
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            defer { link.invalidate() }
            for rep in 0...5 {
                // Travel starts where the tvOS route does, at the top: the previous pass's flings left the list hundreds of
                // rows down, and jumping back is the probe's own repositioning, not a move the route measures.
                if collection.contentOffset.y != 0 {
                    collection.contentOffset = CGPoint(x: collection.contentOffset.x, y: 0)
                }
                try await Task.sleep(for: .milliseconds(400))
                var mediaStart = mediaTime()
                var cpuStart = cpuSeconds()
                var start = CACurrentMediaTime()
                stamps.removeAll(keepingCapacity: true)
                cpuStamps.removeAll(keepingCapacity: true)
                var landed = [Int]()
                var lookupSeconds = 0.0
                for row in route {
                    let lookupStart = CACurrentMediaTime()
                    let candidate = target(row, in: collection)
                    lookupSeconds += CACurrentMediaTime() - lookupStart
                    guard let next = candidate, let glassRow = next.cell.row, let delegate = glassRow.delegate else {
                        report("FAIL request rep=\(rep) row=\(row) landed=\(landed)"); return
                    }
                    // A tap's selection, without its preview (focus travel doesn't tune either).
                    delegate.glassRow(glassRow, touched: next.target)
                    try await Task.sleep(for: .milliseconds(120))
                    guard let cell = collection.cellForItem(at: .init(item: row, section: 0)),
                          let shown = program(in: cell, of: collection), shown.target == next.target,
                          shown.cell.row?.isTouchSelected(next.target) == true else {
                        report("FAIL identity rep=\(rep) row=\(row)"); return
                    }
                    landed.append(row)
                }
                var elapsed = CACurrentMediaTime() - start
                var (ok, advance) = playing(since: mediaStart, elapsed: elapsed)
                guard ok else {
                    report("FAIL playback or samples rep=\(rep) media=\(advance) elapsed=\(elapsed) samples=\(stamps.count)")
                    return
                }
                var gaps = zip(stamps, stamps.dropFirst()).map { Int((($1 - $0) * 1_000_000).rounded()) }
                var frameCPU = zip(cpuStamps, cpuStamps.dropFirst()).map { Int(($1 - $0) / 1_000) }
                report("rep=\(rep) elapsed=\(elapsed) cpu=\(cpuSeconds() - cpuStart) lookup=\(lookupSeconds) "
                    + "media=\(advance) route=\(landed) gapsUs=\(gaps) cpuUs=\(frameCPU)")

                if let frame = collection.layoutAttributesForItem(at: IndexPath(item: flingBase(rep), section: 0))?.frame {
                    collection.contentOffset = CGPoint(x: collection.contentOffset.x, y: frame.minY - PrototypeLayout.guideLead)
                }
                try await Task.sleep(for: .milliseconds(800))
                mediaStart = mediaTime()
                cpuStart = cpuSeconds()
                start = CACurrentMediaTime()
                stamps.removeAll(keepingCapacity: true)
                cpuStamps.removeAll(keepingCapacity: true)
                var rested = [Int]()
                for velocity: CGFloat in [6_000, 6_000, -6_000, -6_000] {
                    let target = await fling(collection, velocity: velocity)
                    try await Task.sleep(for: .milliseconds(120))
                    guard abs(collection.contentOffset.y - target) < 1,
                          let row = collection.indexPathsForVisibleItems.map(\.item).min() else {
                        report("FAIL fling rep=\(rep) y=\(collection.contentOffset.y) expected=\(target)"); return
                    }
                    rested.append(row)
                }
                elapsed = CACurrentMediaTime() - start
                (ok, advance) = playing(since: mediaStart, elapsed: elapsed)
                guard ok else {
                    report("FAIL fling playback or samples rep=\(rep) media=\(advance) elapsed=\(elapsed) samples=\(stamps.count)")
                    return
                }
                gaps = zip(stamps, stamps.dropFirst()).map { Int((($1 - $0) * 1_000_000).rounded()) }
                frameCPU = zip(cpuStamps, cpuStamps.dropFirst()).map { Int(($1 - $0) / 1_000) }
                report("fling rep=\(rep) elapsed=\(elapsed) cpu=\(cpuSeconds() - cpuStart) media=\(advance) "
                    + "rested=\(rested) gapsUs=\(gaps) cpuUs=\(frameCPU)")

                // Horizontal drags across the timeline and back, about 1,000 pt/s, with the same dwell.
                guard let list = collection as? any GuideTimelineDragging,
                      list.timelineDragRange.upperBound - list.timelineDragRange.lowerBound > 1_200 else {
                    report("FAIL pan range"); return
                }
                try await Task.sleep(for: .milliseconds(400))
                mediaStart = mediaTime()
                cpuStart = cpuSeconds()
                start = CACurrentMediaTime()
                stamps.removeAll(keepingCapacity: true)
                cpuStamps.removeAll(keepingCapacity: true)
                let origin = collection.contentOffset.x
                for distance: CGFloat in [600, 600, -600, -600] {
                    let before = collection.contentOffset.x
                    await drag(collection, by: distance, over: 0.6)
                    try await Task.sleep(for: .milliseconds(120))
                    guard abs(collection.contentOffset.x - (before + distance)) < 1 else {
                        report("FAIL pan rep=\(rep) x=\(collection.contentOffset.x) expected=\(before + distance)"); return
                    }
                }
                guard abs(collection.contentOffset.x - origin) < 1 else { report("FAIL pan return rep=\(rep)"); return }
                elapsed = CACurrentMediaTime() - start
                (ok, advance) = playing(since: mediaStart, elapsed: elapsed)
                guard ok else {
                    report("FAIL pan playback or samples rep=\(rep) media=\(advance) elapsed=\(elapsed) samples=\(stamps.count)")
                    return
                }
                gaps = zip(stamps, stamps.dropFirst()).map { Int((($1 - $0) * 1_000_000).rounded()) }
                frameCPU = zip(cpuStamps, cpuStamps.dropFirst()).map { Int(($1 - $0) / 1_000) }
                report("pan rep=\(rep) elapsed=\(elapsed) cpu=\(cpuSeconds() - cpuStart) media=\(advance) gapsUs=\(gaps) cpuUs=\(frameCPU)")
            }
            report("PASS")
        } catch { report("FAIL \(error)") }
    }
}
#endif
