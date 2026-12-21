#if os(tvOS)
#if DEBUG
import FeatureLiveTVCore
import Foundation
import QuartzCore

/// Debug-only frame pacing probe for the guide. Enabled with
/// `defaults write com.thatcube.Plozz GuidePaceProbe -bool YES`; otherwise it never starts.
///
/// While the guide moves it counts display frames and the frames that arrived late (a gap of more than 1.5 refresh
/// intervals, i.e. at least one dropped frame), and logs a `GUIDEPACE` line once a second.
@MainActor
final class GuideFramePacingProbe: NSObject {
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "GuidePaceProbe") }
    /// iPhone and iPad: the touch guide's one probe, fed by its vertical list and every row's timeline scroll.
    static let shared = GuideFramePacingProbe()
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var windowStart: CFTimeInterval = 0
    private var frames = 0
    private var long = 0
    private var dropped = 0
    private var worst: CFTimeInterval = 0
    private var lastMotion: CFTimeInterval = 0
    /// The main run loop's longest busy stretch (woken to going back to sleep) since the last frame: a late frame with a short
    /// one was not the app's main thread (render server or host), a long one was.
    private var busyObserver: CFRunLoopObserver?
    private var busyStart: CFTimeInterval = 0
    private var longestBusy: CFTimeInterval = 0
    /// Per window: the longest main-thread busy stretch of any frame, and how many frames had one over 8 / 12 ms.
    private var maxBusy: CFTimeInterval = 0
    private var busy8 = 0
    private var busy12 = 0

    /// The guide moved (scroll, focus, timeline): keeps the probe counting for the next `idleStop` seconds.
    func noteMotion() {
        guard Self.isEnabled else { return }
        lastMotion = CACurrentMediaTime()
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        LiveTVFrameSpans.isRecording = true
        LiveTVFrameSpans.reset()
        startBusyObserver()
        lastTimestamp = 0
        windowStart = lastMotion
    }

    /// Seconds without motion before the probe stops. Long enough to span the pause between slow presses, so a press
    /// is measured on a running display link (a newly added link's first ticks are irregular).
    static let idleStop: CFTimeInterval = 5

    func stop() {
        LiveTVFrameSpans.isRecording = false
        link?.invalidate()
        link = nil
        if let busyObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), busyObserver, .commonModes) }
        busyObserver = nil
    }

    private func startBusyObserver() {
        guard busyObserver == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                if activity == .afterWaiting {
                    self.busyStart = now
                } else if self.busyStart > 0 {
                    self.longestBusy = max(self.longestBusy, now - self.busyStart)
                    self.busyStart = 0
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        busyObserver = observer
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let interval = link.duration > 0 ? link.duration : 1.0 / 60
        if lastTimestamp > 0 {
            let gap = now - lastTimestamp
            frames += 1
            if gap > interval * 1.5 {
                long += 1
                dropped += max(1, Int((gap / interval).rounded()) - 1)
                // Wall-clock end of the late frame, to line it up with a profiler trace.
                // How long before this frame's start the guide last moved (scroll, card glide, focus): a late frame well after
                // the last motion fell while the screen stood still, so it delayed a content change rather than stuttering.
                NSLog("GUIDEPACE late gapMs=%.1f busyMs=%.1f sinceMotionMs=%.0f at=%.3f", gap * 1000, longestBusy * 1000,
                      max(0, lastTimestamp - lastMotion) * 1000, Date().timeIntervalSince1970)
                // The named main-thread work since the previous frame (inclusive: nested spans count in each).
                let spans = LiveTVFrameSpans.totals.filter { $0.value > 0.001 }.sorted { $0.value > $1.value }.prefix(8)
                    .map { String(format: "%@=%.1f", $0.key, $0.value * 1000) }.joined(separator: " ")
                NSLog("GUIDEPACE spans %@", spans)
            }
            worst = max(worst, gap)
            maxBusy = max(maxBusy, longestBusy)
            if longestBusy > 0.008 { busy8 += 1 }
            if longestBusy > 0.012 { busy12 += 1 }
        }
        lastTimestamp = now
        LiveTVFrameSpans.reset()
        // The busy stretch in progress (this tick runs inside it) counts towards the next frame.
        longestBusy = busyStart > 0 ? CACurrentMediaTime() - busyStart : 0
        if now - windowStart >= 1 {
            flush()
            windowStart = now
        }
        if CACurrentMediaTime() - lastMotion > Self.idleStop {
            flush()
            stop()
        }
    }

    private func flush() {
        guard frames > 0 else { return }
        NSLog("GUIDEPACE frames=%ld long=%ld dropped=%ld worstMs=%.1f maxBusyMs=%.1f busy8=%ld busy12=%ld",
              frames, long, dropped, worst * 1000, maxBusy * 1000, busy8, busy12)
        maxBusy = 0
        busy8 = 0
        busy12 = 0
        frames = 0
        long = 0
        dropped = 0
        worst = 0
    }
}
#endif
#endif
