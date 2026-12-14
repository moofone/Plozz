import CoreModels
import CoreNetworking
import Foundation

/// What a player hands the Sonos session when it opens: derived from the household's saved
/// profiles, the kind of title and the time of day. Pure data so it can be tested.
public struct SonosPlaybackPlan: Equatable, Sendable {
    public var roomID: String
    /// The title's own kind, used for `titleChanges`.
    public var titleKind: SonosProfileKind
    /// The profile to apply now: `.night` while the schedule is on and active, else the
    /// title's kind. `nil` when there is nothing to write.
    public var appliedKind: SonosProfileKind?
    public var titleChanges: [SonosPlaybackChange]
    public var nightChanges: [SonosPlaybackChange]
    public var isNightActive: Bool
    /// Clock time Night lasts until ("07:00").
    public var nightEnds: String
    public var showsVolume: Bool
    public var showsFormat: Bool
}

public enum SonosPlaybackStart {
    /// The plan for a title of `kind` starting at `date`; `nil` when no room is chosen.
    public static func plan(
        profiles: SonosSoundProfiles, kind: SonosProfileKind, at date: Date, calendar: Calendar = .current
    ) -> SonosPlaybackPlan? {
        guard let roomID = profiles.selectedPlayerID else { return nil }
        let titleKind = kind == .night ? SonosProfileKind.tvShows : kind
        let titleChanges = changes(from: profiles.changes(for: titleKind))
        let nightChanges = changes(from: profiles.changes(for: .night))
        let nightActive = profiles.nightSchedule.isActive(at: date, calendar: calendar)
        let applied: SonosProfileKind? = nightActive ? .night : (titleChanges.isEmpty ? nil : titleKind)
        return SonosPlaybackPlan(
            roomID: roomID,
            titleKind: titleKind,
            appliedKind: applied,
            titleChanges: titleChanges,
            nightChanges: nightChanges,
            isNightActive: nightActive,
            nightEnds: clock(minutes: profiles.nightSchedule.endMinutes),
            showsVolume: profiles.showVolumeOnScreen,
            showsFormat: profiles.formatLabelMode != .never
        )
    }

    /// Rows → writes. "Don't change" rows are dropped, a later row wins per setting, and the
    /// volume limit becomes a `.volume` change (the session only ever lowers volume; when both
    /// a start volume and a limit are set the lower one applies).
    public static func changes(from rows: [SonosProfileChange]) -> [SonosPlaybackChange] {
        var order: [SonosSetting] = []
        var values: [SonosSetting: Int] = [:]
        for row in rows {
            guard let setting = row.setting else { continue }
            let target: SonosSetting = setting == .volumeLimit ? .volume : setting
            let value = target.clamped(row.value)
            if values[target] == nil {
                order.append(target)
                values[target] = value
            } else if target == .volume {
                values[target] = min(values[target] ?? value, value)
            } else {
                values[target] = value
            }
        }
        return order.compactMap { setting in values[setting].map { SonosPlaybackChange(setting: setting, value: $0) } }
    }

    /// "HH:mm" for minutes since midnight.
    public static func clock(minutes: Int) -> String {
        let day = 24 * 60
        let normalized = ((minutes % day) + day) % day
        return String(format: "%02d:%02d", normalized / 60, normalized % 60)
    }

    /// Kind of profile for a video of `kind`.
    public static func profileKind(for kind: MediaItemKind) -> SonosProfileKind {
        switch kind {
        case .movie: .movies
        case .episode: .tvShows
        default: .otherVideo
        }
    }

    // MARK: Launching

    /// Looks for the saved room (at most `discoveryTimeout`), builds the session and applies the
    /// profile. `nil`, silently, when Sonos is not set up or the room is not on the network.
    @MainActor
    public static func launch(
        kind: SonosProfileKind,
        store: any SonosSoundProfilesStoring = SonosSoundProfilesStore(namespace: nil),
        discovery: any SonosDiscovering = SonosClient(),
        controller: any SonosControlling = SonosClient(),
        discoveryTimeout: Duration = .seconds(3),
        now: Date = .now
    ) async -> SonosPlaybackSession? {
        let profiles = store.load()
        guard let plan = plan(profiles: profiles, kind: kind, at: now) else {
            PlozzLog.playback.debug("Sonos not set up; playback continues without it.")
            return nil
        }
        let player: SonosPlayer
        if let known = SonosKnownPlayers.player(id: plan.roomID),
           (try? await controller.volume(of: known)) != nil {
            // Found already (the app-wide volume monitor or an earlier title): one quick read checks it is still there,
            // so the profile lands within a moment of Play instead of after a network search.
            player = known
        } else {
            SonosEventTrace.note("searching the network for the room")
            let players: [SonosPlayer]
            do {
                players = try await discovery.discover(timeout: discoveryTimeout)
            } catch {
                PlozzLog.playback.debug("Sonos discovery failed; playback continues without it.")
                return nil
            }
            SonosKnownPlayers.remember(players)
            guard let found = players.first(where: { $0.id == plan.roomID }) else {
                PlozzLog.playback.debug("Saved Sonos room not found; playback continues without it.")
                return nil
            }
            player = found
        }
        if Task.isCancelled { return nil }
        let session = SonosPlaybackSession(
            player: player, controller: controller,
            nightChanges: plan.nightChanges, nightEnds: plan.nightEnds,
            showsVolume: plan.showsVolume, showsFormat: plan.showsFormat
        )
        if !plan.titleChanges.isEmpty {
            await session.apply(kind: plan.titleKind, changes: plan.titleChanges)
        }
        if plan.isNightActive, !plan.nightChanges.isEmpty {
            await session.apply(kind: .night, changes: plan.nightChanges)
        }
        return session
    }
}

/// Speakers found this run, by id, so starting a title does not search the network again.
@MainActor
enum SonosKnownPlayers {
    private static var players: [String: SonosPlayer] = [:]

    static func player(id: String) -> SonosPlayer? { players[id] }

    @discardableResult
    static func remember(_ found: [SonosPlayer]) -> [SonosPlayer] {
        for player in found { players[player.id] = player }
        return found
    }

    static func forget() { players = [:] }
}

#if canImport(SwiftUI) && canImport(UIKit)
import Observation
import SwiftUI

/// Where a player keeps its Sonos session. Created with the player so a UIKit-hosted
/// transport, which does not inherit the SwiftUI environment, can still be handed it.
@MainActor
@Observable
public final class SonosPlaybackHolder {
    public internal(set) var session: SonosPlaybackSession? {
        didSet { session?.contentBadges = contentBadges }
    }
    @ObservationIgnored var contentBadges: [MediaBadge] = [] {
        didSet { session?.contentBadges = contentBadges }
    }
    @ObservationIgnored fileprivate var pendingFinish: Task<Void, Never>?

    public init() {}
}

private struct SonosPlaybackModifier: ViewModifier {
    let holder: SonosPlaybackHolder
    let kind: SonosProfileKind?
    let transportVisible: Bool
    let hostsToast: Bool

    func body(content: Content) -> some View {
        content
            .environment(holder.session)
            .overlay {
                if hostsToast, let session = holder.session {
                    SonosToastHost(session: session, transportVisible: transportVisible)
                }
            }
            .task(id: kind) { await run() }
    }

    private func run() async {
        // A previous run for the same player (kind changed) restores the speaker first.
        await holder.pendingFinish?.value
        guard let kind else { return }
        let started = ContinuousClock.now
        SonosEventTrace.note("player start \(kind.rawValue)")
        let session = await SonosPlaybackStart.launch(kind: kind)
        SonosEventTrace.note("player profile \(session == nil ? "skipped" : "applied") after \(started.duration(to: .now))")
        guard let session else { return }
        holder.session = session
        session.beginPolling()
        SonosPlaybackActivity.runningSessions += 1
        // Sleeping throws on cancellation, which ends the loop when the player goes away.
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        // Teardown. Unstructured so the writes are not cancelled with this task.
        SonosPlaybackActivity.runningSessions -= 1
        holder.session = nil
        holder.pendingFinish = Task { @MainActor in await session.finish() }
    }
}

public extension View {
    /// Starts Sonos for this player: applies the sound profile for `kind`, polls the speaker,
    /// shows the volume toast and restores the speaker when the player goes away. Injects the
    /// session into the environment for optional `@Environment(SonosPlaybackSession.self)` readers.
    /// A `nil` kind waits until the title is known.
    func sonosPlayback(
        _ holder: SonosPlaybackHolder, kind: SonosProfileKind?, transportVisible: Bool, hostsToast: Bool = true
    ) -> some View {
        modifier(SonosPlaybackModifier(
            holder: holder, kind: kind, transportVisible: transportVisible, hostsToast: hostsToast
        ))
    }

    func sonosPlayback(kind: SonosProfileKind?, transportVisible: Bool) -> some View {
        modifier(SonosPlaybackOwningModifier(kind: kind, transportVisible: transportVisible))
    }
}

private struct SonosPlaybackOwningModifier: ViewModifier {
    @State private var holder = SonosPlaybackHolder()
    let kind: SonosProfileKind?
    let transportVisible: Bool

    func body(content: Content) -> some View {
        content.sonosPlayback(holder, kind: kind, transportVisible: transportVisible)
    }
}
#endif
