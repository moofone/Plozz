import Foundation
import Observation

/// In-process handoff from the system intent to the visible, authorized guide.
/// Keeps only the latest request and never persists or logs its text.
@MainActor @Observable
public final class LiveTVSearchInbox {
    public struct Request: Equatable, Identifiable {
        public let id: UUID
        public let title: String
    }

    public static let system = LiveTVSearchInbox()

    public private(set) var pending: Request?

    public init() {}

    @discardableResult
    public func submit(_ title: String) -> Bool {
        let title = String(title.prefix(2_048)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !LiveTVProgramSearchMatcher(title).tokens.isEmpty else { return false }
        pending = Request(id: UUID(), title: title)
        return true
    }

    public func take(id: UUID, isAuthorized: Bool, isVisible: Bool) -> Request? {
        guard isAuthorized, isVisible, let pending, pending.id == id else { return nil }
        self.pending = nil
        return pending
    }
}
