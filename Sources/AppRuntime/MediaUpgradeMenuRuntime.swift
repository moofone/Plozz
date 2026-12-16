import CoreModels
import Foundation
import SeerService

/// Connects an explicit item-menu action to the active viewer's owned source.
@MainActor
public struct MediaUpgradeMenuRuntime {
    private let seer: SeerService
    private let accounts: AccountsProvidersModel
    private let preferredTarget: (@MainActor (MediaItem) -> BetterVersionQualityTarget?)?
    private let feedback: @MainActor (String, LocalizedStringResource) -> Void

    public init(
        seer: SeerService, accounts: AccountsProvidersModel,
        preferredTarget: (@MainActor (MediaItem) -> BetterVersionQualityTarget?)? = nil,
        feedback: @escaping @MainActor (String, LocalizedStringResource) -> Void
    ) {
        self.seer = seer
        self.accounts = accounts
        self.preferredTarget = preferredTarget
        self.feedback = feedback
    }

    func isAvailable(for item: MediaItem, additionalSources: () -> [MediaSourceRef]) -> Bool {
        eligibleItem(for: item, additionalSources: additionalSources) != nil
    }

    /// A series has no single file to assess, so it is offered whenever Sonarr is
    /// configured for this profile and the series is owned on an active account.
    func isSeriesAvailable(for item: MediaItem) -> Bool {
        ownedSeries(item) != nil
    }

    private func ownedSeries(_ item: MediaItem) -> (profileID: String, account: String)? {
        guard accounts.localProviders == nil, item.kind == .series,
              let source = item.sourceAccountID, accounts.activeAccountIDs.contains(source),
              let profileID = seer.upgradeSearchProfile(forSeries: item)
        else { return nil }
        return (profileID, source)
    }

    /// Season numbers the owning library actually has, ascending and unique.
    func seasons(for series: MediaItem) async -> [Int] {
        guard let owned = ownedSeries(series), let provider = accounts.provider(forAccountID: owned.account),
              let children = try? await provider.children(of: series.id)
        else { return [] }
        return Self.seasonNumbers(in: children)
    }

    static func seasonNumbers(in children: [MediaItem]) -> [Int] {
        Array(Set(children.filter { $0.kind == .season }.compactMap(\.seasonNumber).filter { $0 >= 0 })).sorted()
    }

    func submit(forSeries series: MediaItem, scope: SeriesUpgradeScope) {
        guard let owned = ownedSeries(series),
              let account = accounts.accounts.first(where: { $0.id == owned.account })
        else { return }
        let profileID = owned.profileID
        let source = owned.account
        let generation = accounts.activeSignInGeneration
        let revision = accounts.credentialRevision(account)
        let authorization = seer.requestAuthorizationGeneration
        func current() -> Bool {
            guard seer.upgradeSettingsProfileID == profileID, seer.requestAuthorizationGeneration == authorization,
                  accounts.activeSignInGeneration == generation, accounts.localProviders == nil,
                  accounts.activeAccountIDs.contains(source),
                  let liveAccount = accounts.accounts.first(where: { $0.id == source })
            else { return false }
            return accounts.credentialRevision(liveAccount) == revision && accounts.tokenResolver(source) != nil
        }
        Task {
            do {
                try await seer.searchForUpgrade(
                    ofSeries: series, scope: scope, expectedProfileID: profileID, sourceIsAuthorized: current,
                    onStarted: { feedback("magnifyingglass", "Submitting upgrade search…") }
                )
                guard current() else { return }
                feedback("checkmark.circle", "Upgrade search queued. A replacement isn’t guaranteed.")
            } catch let error as ArrUpgradeFailure {
                guard current(), error != .cancelled else { return }
                feedback("exclamationmark.circle", error.message)
            } catch {
                guard current(), !Task.isCancelled else { return }
                feedback("exclamationmark.circle", ArrUpgradeFailure.unavailable.message)
            }
        }
    }

    private func eligibleItem(for item: MediaItem, additionalSources: () -> [MediaSourceRef]) -> MediaItem? {
        guard accounts.localProviders == nil, item.kind != .series,
              let target = seer.upgradeQualityTarget(for: item, preferredTarget: preferredTarget?(item))
        else { return nil }
        return Self.belowTargetItem(item, target: target, additionalSources: additionalSources(),
                                    activeAccountIDs: accounts.activeAccountIDs)
    }

    static func belowTargetItem(
        _ item: MediaItem, target: MediaUpgradeQualityTarget,
        additionalSources: [MediaSourceRef], activeAccountIDs: Set<String>
    ) -> MediaItem? {
        var owned = item
        if item.sourceAccountID == nil {
            // A pinned discovery movie can keep its card ID after local validation.
            // Only bind an actual attached library file, never an index hint. Episode
            // parent IDs are server-specific and cannot be transferred this way.
            guard item.kind == .movie, item.locallyValidatedPlayableSource, !item.opensExternalSource,
                  let source = item.sources.first(where: {
                      $0.kind == .movie && activeAccountIDs.contains($0.accountID) && !$0.itemID.isEmpty
                          && $0.versions.contains { !$0.isExternalSource && $0.externalLink == nil }
                  }) else { return nil }
            owned = item.selectingSource(source)
        }
        guard target.assess(of: owned, additionalSources: additionalSources,
                            activeAccountIDs: activeAccountIDs) == .belowTarget else { return nil }
        return owned
    }

    func submit(for item: MediaItem, additionalSources: () -> [MediaSourceRef]) {
        guard let item = eligibleItem(for: item, additionalSources: additionalSources),
              let profileID = seer.upgradeSearchProfile(for: item),
              let source = item.sourceAccountID,
              let account = accounts.accounts.first(where: { $0.id == source }),
              let provider = accounts.provider(forAccountID: source)
        else { return }
        let generation = accounts.activeSignInGeneration
        let revision = accounts.credentialRevision(account)
        let authorization = seer.requestAuthorizationGeneration
        func current() -> Bool {
            guard seer.upgradeSettingsProfileID == profileID, seer.requestAuthorizationGeneration == authorization,
                  accounts.activeSignInGeneration == generation, accounts.localProviders == nil,
                  accounts.activeAccountIDs.contains(source),
                  let liveAccount = accounts.accounts.first(where: { $0.id == source })
            else { return false }
            return accounts.credentialRevision(liveAccount) == revision && accounts.tokenResolver(source) != nil
        }
        Task {
            do {
                try await seer.searchForUpgrade(
                    of: item, expectedProfileID: profileID, sourceIsAuthorized: current,
                    onStarted: { feedback("magnifyingglass", "Submitting upgrade search…") }
                ) { seriesID in
                    let series = try await provider.item(id: seriesID)
                    guard series.sourceAccountID == nil || series.sourceAccountID == source else {
                        throw ArrUpgradeFailure.noExactMatch
                    }
                    return series
                }
                guard current() else { return }
                feedback("checkmark.circle", "Upgrade search queued. A replacement isn’t guaranteed.")
            } catch let error as ArrUpgradeFailure {
                guard current(), error != .cancelled else { return }
                feedback("exclamationmark.circle", error.message)
            } catch {
                guard current(), !Task.isCancelled else { return }
                feedback("exclamationmark.circle", ArrUpgradeFailure.unavailable.message)
            }
        }
    }
}
