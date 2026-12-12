import Foundation

/// How long a launch, or an iCloud setup restore, took: fixed milestones in whole milliseconds since the process started,
/// plus fixed categories. Nothing else, so it can go to crash reports as is.
public struct LaunchDiagnostic: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The first screen took longer than ``LaunchDiagnostics/slowLaunchMilliseconds``.
        case slow
        /// The previous launch of this build never reached a first screen and was never sent to the background.
        case unfinished
        /// Restoring setup from iCloud took longer than ``LaunchDiagnostics/slowRestoreMilliseconds`` or did not finish.
        case restore
    }

    /// In launch order. The restore milestones are reached only when a restore runs.
    public enum Mark: String, Codable, Sendable, CaseIterable {
        case appInit, launchPrepared, stateReady, interfaceReady
        case restoreStarted, restoreProfiles, restoreServers, restoreLiveTVSources, restoreSignIn, restoreStalled
        case restoreFinished, firstScreen
    }

    public enum Restore: String, Codable, Sendable {
        /// No restore ran.
        case none
        case running, restored, unavailable, manual, cancelled
    }

    /// The first screen the launch ended on.
    public enum Screen: String, Codable, Sendable {
        case content, profiles, profileSetup, accountSetup, consent, onboarding, restoreUnavailable, setupUnavailable, error
    }

    /// Larger values are clamped: a day.
    public static let maximumMilliseconds = 86_400_000

    public let kind: Kind
    /// Milliseconds since the process started (or since `appInit` for a prewarmed launch), by ``Mark`` raw value.
    public let marks: [String: Int]
    public let restore: Restore
    /// A restore was still pending from an earlier launch, so this launch opened on "Restoring setup from iCloud".
    public let restorePendingAtLaunch: Bool
    public let screen: Screen?
    /// The system started the process ahead of use, so timing starts at `appInit` instead.
    public let prewarmed: Bool

    public init(
        kind: Kind, marks: [Mark: Int], restore: Restore = .none, restorePendingAtLaunch: Bool = false,
        screen: Screen? = nil, prewarmed: Bool = false
    ) {
        self.kind = kind
        self.marks = Dictionary(uniqueKeysWithValues: marks.map {
            ($0.key.rawValue, min(max(0, $0.value), Self.maximumMilliseconds))
        })
        self.restore = restore
        self.restorePendingAtLaunch = restorePendingAtLaunch
        self.screen = screen
        self.prewarmed = prewarmed
    }

    public func milliseconds(at mark: Mark) -> Int? { marks[mark.rawValue] }

    /// Every key is a known mark and every value in range; a decoded record from elsewhere is checked with this.
    public var isValid: Bool {
        !marks.isEmpty && marks.allSatisfy { Mark(rawValue: $0.key) != nil && (0...Self.maximumMilliseconds).contains($0.value) }
    }

    /// The latest mark reached.
    public var last: Mark? {
        Mark.allCases.filter { marks[$0.rawValue] != nil }.max { marks[$0.rawValue]! < marks[$1.rawValue]! }
    }

    /// The mark that ended the longest wait, measured from the mark before it in time (or from process start). For a restore,
    /// only the restore's own marks count.
    public var slowest: Mark? {
        let considered = kind == .restore ? Mark.allCases.filter { $0.rawValue.hasPrefix("restore") } : Mark.allCases
        let reached = considered.compactMap { mark in marks[mark.rawValue].map { (mark, $0) } }.sorted { $0.1 < $1.1 }
        var previous = kind == .restore ? (reached.first?.1 ?? 0) : 0
        var best: (Mark, Int)?
        for (mark, at) in reached {
            let gap = at - previous
            if best == nil || gap > best!.1 { best = (mark, gap) }
            previous = at
        }
        return best?.0
    }

    /// What the report measures: to the first screen, to the last mark reached, or the restore's own length.
    public var totalMilliseconds: Int {
        switch kind {
        case .slow: milliseconds(at: .firstScreen) ?? 0
        case .unfinished: last.flatMap { milliseconds(at: $0) } ?? 0
        case .restore:
            (milliseconds(at: .restoreFinished) ?? last.flatMap { milliseconds(at: $0) } ?? 0)
                - (milliseconds(at: .restoreStarted) ?? 0)
        }
    }
}

/// Records this launch's milestones and hands slow, unfinished and long-restore reports to a crash reporter once one starts.
/// Recording stays on this device until then. The launch in progress is saved after each milestone, so a launch that
/// never reaches a first screen is reported by the next one.
public final class LaunchDiagnostics: @unchecked Sendable {
    public typealias Sink = @Sendable (LaunchDiagnostic) -> Void

    public static let shared = LaunchDiagnostics()
    public static let slowLaunchMilliseconds = 8_000
    public static let slowRestoreMilliseconds = 8_000
    static let storageKey = "com.plozz.launchDiagnostics.inProgress.v1"

    private struct InProgress: Codable {
        var build: String
        var marks: [String: Int]
        var restore: LaunchDiagnostic.Restore
        var restorePendingAtLaunch: Bool
        var prewarmed: Bool
        var backgrounded: Bool
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private var origin: Date?
    private var current: InProgress?
    private var finished = false
    private var restoreReported = false
    private var pending: [LaunchDiagnostic] = []
    private var sink: Sink?

    public init(defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
    }

    /// Starts recording this launch, measured from `processStart` (when known and plausible) and reports the previous launch
    /// of the same build if it never reached a first screen. Only the first call counts; before it, every other call does nothing.
    public func begin(build: String, processStart: Date? = LaunchDiagnostics.processStartDate(), prewarmed: Bool = false) {
        lock.withLock {
            guard current == nil else { return }
            let appInit = now()
            if !prewarmed, let processStart, processStart <= appInit, appInit.timeIntervalSince(processStart) < 600 {
                origin = processStart
            } else {
                origin = appInit
            }
            if let data = defaults.data(forKey: Self.storageKey),
               let previous = try? JSONDecoder().decode(InProgress.self, from: data),
               previous.build == build, !previous.backgrounded {
                let marks = Dictionary(uniqueKeysWithValues: previous.marks.compactMap { key, value in
                    LaunchDiagnostic.Mark(rawValue: key).map { ($0, value) }
                })
                let diagnostic = LaunchDiagnostic(
                    kind: .unfinished, marks: marks, restore: previous.restore,
                    restorePendingAtLaunch: previous.restorePendingAtLaunch, prewarmed: previous.prewarmed
                )
                if diagnostic.isValid { pending.append(diagnostic) }
            }
            current = InProgress(
                build: build, marks: [:], restore: .none, restorePendingAtLaunch: false, prewarmed: prewarmed,
                backgrounded: false
            )
            record(.appInit, at: appInit)
        }
        deliver()
    }

    /// Records the first time a milestone is reached.
    public func mark(_ mark: LaunchDiagnostic.Mark) {
        lock.withLock { record(mark, at: now()) }
    }

    /// The launch opened with a restore still pending from an earlier launch.
    public func noteRestorePendingAtLaunch() {
        lock.withLock {
            guard current != nil, !finished else { return }
            current?.restorePendingAtLaunch = true
            save()
        }
    }

    public func restoreStarted() {
        lock.withLock {
            guard current != nil else { return }
            current?.restore = .running
            restoreReported = false
            current?.marks[LaunchDiagnostic.Mark.restoreFinished.rawValue] = nil
            record(.restoreStarted, at: now(), replacing: true)
        }
    }

    public func restoreActivity(_ activity: InitialSetupRestorationActivity) {
        let mark: LaunchDiagnostic.Mark? = switch activity {
        case .checkingICloud: nil
        case .profilesAndSettings: .restoreProfiles
        case .servers: .restoreServers
        case .liveTVSources: .restoreLiveTVSources
        case .signingInToServers: .restoreSignIn
        }
        guard let mark else { return }
        self.mark(mark)
    }

    /// A restore ended. One that took longer than ``slowRestoreMilliseconds``, failed, or was given up for manual setup is
    /// reported once; a cancelled one (iCloud Sync turned off) is not.
    public func restoreFinished(_ outcome: LaunchDiagnostic.Restore) {
        lock.withLock {
            guard let started = current?.marks[LaunchDiagnostic.Mark.restoreStarted.rawValue],
                  current?.restore == .running else { return }
            current?.restore = outcome
            record(.restoreFinished, at: now(), replacing: true)
            guard !restoreReported, let state = current else { return }
            let length = (state.marks[LaunchDiagnostic.Mark.restoreFinished.rawValue] ?? started) - started
            guard outcome == .unavailable || outcome == .manual
                    || (outcome == .restored && length > Self.slowRestoreMilliseconds) else { return }
            restoreReported = true
            pending.append(diagnostic(.restore, from: state))
        }
        deliver()
    }

    /// The launch reached its first screen. A launch slower than ``slowLaunchMilliseconds`` is reported once. Returns the
    /// launch's marks the first time, for the local log.
    @discardableResult
    public func finish(screen: LaunchDiagnostic.Screen) -> [String: Int]? {
        let marks: [String: Int]? = lock.withLock {
            guard current != nil, !finished else { return nil }
            record(.firstScreen, at: now())
            finished = true
            defaults.removeObject(forKey: Self.storageKey)
            guard let state = current else { return nil }
            if !state.backgrounded,
               (state.marks[LaunchDiagnostic.Mark.firstScreen.rawValue] ?? 0) > Self.slowLaunchMilliseconds {
                pending.append(diagnostic(.slow, from: state, screen: screen))
            }
            return state.marks
        }
        deliver()
        return marks
    }

    /// Leaving the foreground mid-launch makes its timing meaningless, so it is neither slow nor unfinished.
    public func noteBackground() {
        lock.withLock {
            guard current != nil, !finished else { return }
            current?.backgrounded = true
            save()
        }
    }

    /// Reports recorded so far are delivered now, later ones as they happen, until ``stop()``.
    public func start(sink: @escaping Sink) {
        lock.withLock { self.sink = sink }
        deliver()
    }

    public func stop() {
        lock.withLock { sink = nil }
    }

    // MARK: Private (call with `lock` held unless noted)

    private func record(_ mark: LaunchDiagnostic.Mark, at date: Date, replacing: Bool = false) {
        guard let origin, current != nil else { return }
        guard replacing || current?.marks[mark.rawValue] == nil else { return }
        let elapsed = Int((date.timeIntervalSince(origin) * 1_000).rounded())
        current?.marks[mark.rawValue] = min(max(0, elapsed), LaunchDiagnostic.maximumMilliseconds)
        save()
    }

    private func save() {
        guard !finished, let current, let data = try? JSONEncoder().encode(current) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private func diagnostic(
        _ kind: LaunchDiagnostic.Kind, from state: InProgress, screen: LaunchDiagnostic.Screen? = nil
    ) -> LaunchDiagnostic {
        let marks = Dictionary(uniqueKeysWithValues: state.marks.compactMap { key, value in
            LaunchDiagnostic.Mark(rawValue: key).map { ($0, value) }
        })
        return LaunchDiagnostic(
            kind: kind, marks: marks, restore: state.restore, restorePendingAtLaunch: state.restorePendingAtLaunch,
            screen: screen, prewarmed: state.prewarmed
        )
    }

    /// Without the lock: the sink may call back in.
    private func deliver() {
        let (sink, reports): (Sink?, [LaunchDiagnostic]) = lock.withLock {
            guard let sink else { return (nil, []) }
            defer { pending.removeAll() }
            return (sink, pending)
        }
        guard let sink else { return }
        for report in reports { sink(report) }
    }

    /// When the kernel started this process; `nil` if it cannot be read.
    public static func processStartDate() -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        guard start.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}
