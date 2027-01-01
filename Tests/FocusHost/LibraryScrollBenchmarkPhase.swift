import Foundation

/// One stretch of remote input. The remote test names them, the app times them.
/// `new` stretches reach titles whose artwork has not been on screen, `seen` ones go back over them.
enum LibraryScrollBenchmarkPhase: String, CaseIterable, Codable {
    /// From asking for the library until its first posters are drawn. The app times this one itself.
    case open
    /// Moving onto the A–Z rail, which jumps to a letter far away.
    case jump
    case idle
    case slowNew = "slow-new", slowSeen = "slow-seen"
    case normalNew = "normal-new", normalSeen = "normal-seen"
    case quickNew = "quick-new", quickSeen = "quick-seen"
    case holdNew = "hold-new", holdSeen = "hold-seen"
    case reversals
    case sidewaysSlow = "sideways-slow", sidewaysQuick = "sideways-quick"
    case longHold = "long-hold"

    enum Edge: String, CaseIterable { case begin, end }

    static let prefix = "com.plozz.library-scroll-benchmark."
    static let finished = prefix + "finished"

    func notification(_ edge: Edge) -> String { Self.prefix + rawValue + "." + edge.rawValue }

    /// Reaches the other process on the same device in well under a millisecond, so both sides share one clock.
    static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true
        )
    }
}
