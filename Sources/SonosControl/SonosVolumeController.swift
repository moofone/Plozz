import Foundation
import Observation

/// Speaker state as last *confirmed* by the speaker. The UI renders this, never
/// a guess: an unreachable speaker is shown as stale, not as volume 0.
public struct SonosSpeakerState: Equatable, Sendable {
    public var volume: Int?
    public var isMuted: Bool?
    public var inputFormat: SonosInputFormat?
    public var confirmedAt: Date?
    public var lastError: SonosError?

    public init() {}

    public var isReachable: Bool { lastError == nil && confirmedAt != nil }
}

/// Owns the one speaker connection for the app. Volume requests are applied
/// strictly one at a time; presses that arrive while a request is in flight
/// are coalesced into the next one, so a held button cannot queue a burst.
@MainActor
@Observable
public final class SonosVolumeController {
    public private(set) var settings: SonosVolumeSettings
    public private(set) var state = SonosSpeakerState()
    /// Bumped whenever the confirmed volume or mute changes, so an overlay can
    /// show itself only on real changes.
    public private(set) var changeCount = 0

    private let makeClient: (SonosSpeaker) -> SonosSpeakerClient
    private let now: () -> Date
    private var pendingDelta = 0
    private var isApplying = false
    /// Fences results that belong to a speaker/setting that has since changed.
    private var generation = 0

    public init(
        settings: SonosVolumeSettings,
        makeClient: @escaping (SonosSpeaker) -> SonosSpeakerClient = { SonosSpeakerClient(speaker: $0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.settings = settings
        self.makeClient = makeClient
        self.now = now
    }

    public var isActive: Bool { settings.activeSpeaker != nil }

    public func update(settings newSettings: SonosVolumeSettings) {
        guard newSettings != settings else { return }
        let speakerChanged = newSettings.activeSpeaker != settings.activeSpeaker
        settings = newSettings
        if speakerChanged {
            generation &+= 1
            pendingDelta = 0
            state = SonosSpeakerState()
        }
    }

    /// Reads volume, mute and input format. Read-only; safe to call any time.
    public func refresh() async {
        guard let speaker = settings.activeSpeaker else { return }
        let token = generation
        let client = makeClient(speaker)
        do {
            async let volume = client.volume()
            async let muted = client.isMuted()
            async let format = client.inputFormat()
            let result = try await (volume, muted, format)
            guard token == generation else { return }
            confirm(volume: result.0, muted: result.1)
            state.inputFormat = result.2
        } catch {
            guard token == generation else { return }
            fail(error)
        }
    }

    /// Requests a relative change. Positive raises, negative lowers.
    public func adjustVolume(by delta: Int) async {
        guard settings.activeSpeaker != nil, delta != 0 else { return }
        pendingDelta += delta
        guard !isApplying else { return }
        isApplying = true
        defer { isApplying = false }
        while pendingDelta != 0, let speaker = settings.activeSpeaker {
            let step = min(max(pendingDelta, -SonosSpeakerClient.maximumStep), SonosSpeakerClient.maximumStep)
            pendingDelta -= step
            let token = generation
            do {
                let volume = try await makeClient(speaker)
                    .adjustVolume(by: step, maximumVolume: settings.maximumVolume)
                guard token == generation else { return }
                confirm(volume: volume, muted: state.isMuted)
            } catch {
                guard token == generation else { return }
                pendingDelta = 0
                fail(error)
            }
        }
    }

    public func toggleMute() async {
        guard let speaker = settings.activeSpeaker, let muted = state.isMuted else { return }
        let token = generation
        let client = makeClient(speaker)
        do {
            try await client.setMuted(!muted)
            let confirmed = try await client.isMuted()
            guard token == generation else { return }
            confirm(volume: state.volume, muted: confirmed)
        } catch {
            guard token == generation else { return }
            fail(error)
        }
    }

    private func confirm(volume: Int?, muted: Bool?) {
        let changed = volume != state.volume || muted != state.isMuted
        state.volume = volume
        state.isMuted = muted
        state.confirmedAt = now()
        state.lastError = nil
        if changed { changeCount &+= 1 }
    }

    private func fail(_ error: Error) {
        // Keep the last confirmed values for display, marked stale by the error.
        state.lastError = (error as? SonosError) ?? .transport(String(describing: error))
    }
}
