import CoreModels
import Foundation
import SeerService

/// Connects an explicit item-menu action to the active viewer's owned source.
@MainActor
public struct MediaUpgradeMenuRuntime {
    private let seer: SeerService
    private let accounts: AccountsProvidersModel
    private let feedback: @MainActor (String, LocalizedStringResource) -> Void

    public init(
        seer: SeerService, accounts: AccountsProvidersModel,
        feedback: @escaping @MainActor (String, LocalizedStringResource) -> Void
    ) {
        self.seer = seer
        self.accounts = accounts
        self.feedback = feedback
    }

    func isAvailable(for item: MediaItem, additionalSources: () -> [MediaSourceRef]) -> Bool {
        guard accounts.localProviders == nil, let target = seer.upgradeQualityTarget(for: item),
              target.video != nil || target.audio != .bestAvailable else { return false }
        let active = accounts.activeAccountIDs
        guard let source = item.sourceAccountID, active.contains(source) else { return false }
        return target.assess(of: item, additionalSources: additionalSources(), activeAccountIDs: active) == .belowTarget
    }

    func submit(for item: MediaItem, additionalSources: () -> [MediaSourceRef]) {
        guard isAvailable(for: item, additionalSources: additionalSources),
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
