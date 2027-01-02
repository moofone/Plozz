import CoreModels
import FeatureLiveTVCore
import Foundation
import ProviderIPTV

extension AccountsProvidersModel {
    public func makeLiveTVVODFilterModel(
        adultAccess: @escaping @MainActor () -> LiveTVAdultAccess? = { nil },
        onFilterChanged: @escaping @MainActor (_ accountID: String) -> Void = { _ in }
    ) -> LiveTVVODFilterModel {
        LiveTVVODFilterModel(
            isSupported: { [weak self] accountID in
                self?.supportsIPTVVODFilter(accountID: accountID) ?? false
            },
            loadFilter: { [weak self] accountID in
                guard let self else { return .standard }
                return IPTVVODFilterStore(
                    accountID: accountID, namespace: self.activeProfileNamespace
                ).loadFilter()
            },
            loadCachedInventory: { [weak self] accountID in
                guard let self else { return .empty }
                return IPTVVODFilterStore(
                    accountID: accountID, namespace: self.activeProfileNamespace
                ).loadInventory()
            },
            fetchInventory: { [weak self] accountID in
                let provider: IPTVProvider? = await MainActor.run {
                    guard let self, self.supportsIPTVVODFilter(accountID: accountID) else { return nil }
                    return self.provider(forAccountID: accountID) as? IPTVProvider
                }
                guard let provider else { return .empty }
                return try await provider.vodInventory()
            },
            saveFilter: { [weak self] accountID, filter in
                guard let self, self.supportsIPTVVODFilter(accountID: accountID) else {
                    throw AppError.unauthorized
                }
                let store = IPTVVODFilterStore(
                    accountID: accountID, namespace: self.activeProfileNamespace
                )
                try store.save(filter: filter)
                self.bumpVODFilterRevision()
                onFilterChanged(accountID)
            },
            adultAccess: adultAccess
        )
    }

    func supportsIPTVVODFilter(accountID: String) -> Bool {
        guard !activeProfileAwaitsIdentity,
              let account = accounts.first(where: { $0.id == accountID }),
              account.server.provider == .iptv else { return false }
        return true
    }
}
