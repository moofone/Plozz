import CoreModels
import Foundation
import Observation

/// State behind the tvOS "Request a better version" sheet for an IPTV movie or episode.
///
/// On ``start()`` it runs two lookups concurrently in one task group it owns: the
/// stream's real quality (item facts if they already state a resolution, otherwise ONE
/// bounded header probe) and Seerr's availability. ``cancel()`` (sheet dismissed) cancels
/// both. Nothing is read before ``start()``: IPTV panels often allow only 1-2 connections.
/// Every result is dropped if the profile policy flipped while it was in flight.
@MainActor
@Observable
public final class IPTVBetterVersionModel {
    public enum StreamState: Equatable, Sendable {
        case scanning
        case known(MediaSourceMetadata)
        case unknown
    }

    public enum SeerrState: Equatable, Sendable {
        case checking
        /// The lookup failed; the page already offered Request, so it stays offered.
        case failed
        /// Seerr already has it (or nothing more can be requested).
        case inLibrary
        case status(IPTVSeerrRequestState.Presentation)
    }

    public typealias StreamProbe = @Sendable (MediaItem) async -> ProbedStreamFacts?
    public typealias AvailabilityLookup = @Sendable (MediaItem) async -> MediaRequestAvailability?

    public let item: MediaItem
    public let target: IPTVBetterVersionTarget
    public private(set) var stream: StreamState
    public private(set) var seerr: SeerrState = .checking
    /// The profile policy no longer allows Seerr; the sheet should close.
    public private(set) var isRevoked = false

    @ObservationIgnored private let seerrSubject: MediaItem
    @ObservationIgnored private let lookupAvailability: AvailabilityLookup
    @ObservationIgnored private let probeStream: StreamProbe?
    @ObservationIgnored private let isAllowed: @MainActor () -> Bool
    @ObservationIgnored private let deadline: Duration
    @ObservationIgnored private var task: Task<Void, Never>?

    /// - Parameters:
    ///   - seerrSubject: what Seerr is asked about: the movie, or the episode's series.
    ///   - probeStream: the one-shot header probe; `nil` when the provider has none.
    ///   - isAllowed: the profile's live Seerr policy, re-read before publishing and submitting.
    ///   - deadline: overall time the stream read may take before it reads as unknown.
    public init?(
        item: MediaItem,
        seerrSubject: MediaItem,
        lookupAvailability: @escaping AvailabilityLookup,
        probeStream: StreamProbe?,
        isAllowed: @escaping @MainActor () -> Bool,
        deadline: Duration = .seconds(6)
    ) {
        guard let target = IPTVBetterVersionTarget(kind: item.kind) else { return nil }
        self.item = item
        self.target = target
        self.seerrSubject = seerrSubject
        self.lookupAvailability = lookupAvailability
        self.probeStream = probeStream
        self.isAllowed = isAllowed
        self.deadline = deadline
        if IPTVBetterVersionTarget.hasResolution(item.mediaInfo), let info = item.mediaInfo {
            stream = .known(info)
        } else {
            stream = probeStream == nil ? .unknown : .scanning
        }
    }

    public var verdict: IPTVBetterVersionTarget.Verdict {
        guard case .known(let info) = stream else { return .unknown }
        return target.assess(info)
    }

    public var canRequest: Bool {
        guard !isRevoked else { return false }
        switch seerr {
        case .failed, .status(.request): return true
        case .checking, .inLibrary, .status: return false
        }
    }

    /// Request is shown (disabled while Seerr is still being asked) rather than absent.
    public var showsRequest: Bool {
        guard !isRevoked else { return false }
        return seerr == .checking || canRequest
    }

    /// Request is the default focus unless the stream already meets the target.
    public var requestIsDefaultFocus: Bool { canRequest && verdict != .meetsTarget }

    /// Starts both lookups once. Safe to call again.
    public func start() {
        guard task == nil, !isRevoked else { return }
        task = Task { [weak self] in await self?.run() }
    }

    /// Cancels both lookups (sheet dismissed, item changed).
    public func cancel() {
        task?.cancel()
        task = nil
    }

    /// Runs `submit` only if the profile still allows Seerr; otherwise revokes the sheet.
    @discardableResult
    public func submitRequest(_ submit: () -> Void) -> Bool {
        guard canRequest, isAllowed() else {
            if !isAllowed() { revoke() }
            return false
        }
        submit()
        return true
    }

    private enum Outcome: Sendable {
        case stream(ProbedStreamFacts?)
        case seerr(MediaRequestAvailability?)
        case deadline
        case idle
    }

    private func run() async {
        let item = item, subject = seerrSubject, lookup = lookupAvailability
        let probe = stream == .scanning ? probeStream : nil
        let deadline = deadline
        // The probe runs in its own task so the deadline can publish `.unknown` at once and
        // cancel just the probe, without waiting for it to wind down or for Seerr to answer.
        let probeTask = probe.map { probe in Task { await probe(item) } }
        await withTaskGroup(of: Outcome.self) { group in
            group.addTask { .seerr(await lookup(subject)) }
            if let probeTask {
                group.addTask {
                    .stream(await withTaskCancellationHandler { await probeTask.value } onCancel: { probeTask.cancel() })
                }
                group.addTask {
                    do { try await Task.sleep(for: deadline) } catch { return .idle }
                    return .deadline
                }
            }
            for await outcome in group {
                apply(outcome)
                if case .deadline = outcome { probeTask?.cancel() }
                if isRevoked || (stream != .scanning && seerr != .checking) { group.cancelAll() }
            }
        }
    }

    private func apply(_ outcome: Outcome) {
        guard !Task.isCancelled else { return }
        guard isAllowed() else { revoke(); return }
        switch outcome {
        case .stream(let facts):
            guard stream == .scanning else { return }
            stream = facts.map { .known($0.applying(to: item.mediaInfo)) } ?? .unknown
        case .deadline:
            if stream == .scanning { stream = .unknown }
        case .seerr(let availability):
            guard let availability else { seerr = .failed; return }
            seerr = IPTVSeerrRequestState.presentation(for: item, availability: availability)
                .map { .status($0) } ?? .inLibrary
        case .idle:
            break
        }
    }

    private func revoke() {
        isRevoked = true
        cancel()
    }
}
