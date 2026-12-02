import CoreModels
import Foundation
import Observation

/// The extra XMLTV guides a user added to an IPTV account (Settings → Live TV → source → Extra Guides).
/// They fill channels the provider's own guide has no listings for; they never replace it.
/// The model owns the list rules; the app supplies how an account's list is read and saved.
@MainActor
@Observable
public final class LiveTVExtraGuidesModel {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let url: URL
        public let loadedAt: Date?
        public let channelCount: Int?
        public let couldNotLoad: Bool
        public var id: String { url.absoluteString }

        public init(url: URL, loadedAt: Date? = nil, channelCount: Int? = nil, couldNotLoad: Bool = false) {
            self.url = url
            self.loadedAt = loadedAt
            self.channelCount = channelCount
            self.couldNotLoad = couldNotLoad
        }
    }

    public enum Issue: Equatable, Sendable {
        case invalidAddress, duplicate, tooMany, couldNotSave

        public var message: LocalizedStringResource {
            switch self {
            case .invalidAddress: "Enter a web address starting with http:// or https://."
            case .duplicate: "This guide is already added."
            case .tooMany: "No more guides can be added."
            case .couldNotSave: "The guide couldn't be saved. Please try again."
            }
        }
    }

    public enum AlternateAddressIssue: Equatable, Sendable {
        case invalidAddress, duplicate, tooMany, couldNotSave

        public var message: LocalizedStringResource {
            switch self {
            case .invalidAddress: "Enter a server address starting with http:// or https://."
            case .duplicate: "This server address is already added."
            case .tooMany: "No more backup server addresses can be added."
            case .couldNotSave: "The server address couldn't be saved. Please try again."
            }
        }
    }

    /// The account's guides with their status; nil when the account has no extra guides (it is not an IPTV account).
    public typealias Load = @MainActor (_ accountID: String) -> [Entry]?
    public typealias Save = @MainActor (_ accountID: String, _ urls: [URL]) throws -> Void
    /// The account's preferred Xtream live stream format; nil for non-Xtream accounts.
    public typealias LoadLiveStreamFormat = @MainActor (_ accountID: String) -> IPTVCredential.LiveStreamFormat?
    public typealias SaveLiveStreamFormat = @MainActor (_ accountID: String, _ format: IPTVCredential.LiveStreamFormat) throws -> Void
    /// The account's Xtream backup server addresses; nil for non-Xtream accounts.
    public typealias LoadAlternateAddresses = @MainActor (_ accountID: String) -> [URL]?
    public typealias SaveAlternateAddresses = @MainActor (_ accountID: String, _ urls: [URL]) throws -> Void

    public static let maximumGuides = 31
    public static let maximumAlternateAddresses = IPTVCredential.maximumAlternateAddresses

    public private(set) var issue: Issue?
    public private(set) var alternateAddressIssue: AlternateAddressIssue?
    private var revision = 0
    @ObservationIgnored private let load: Load
    @ObservationIgnored private let save: Save
    @ObservationIgnored private let loadLiveStreamFormat: LoadLiveStreamFormat
    @ObservationIgnored private let saveLiveStreamFormat: SaveLiveStreamFormat
    @ObservationIgnored private let loadAlternateAddresses: LoadAlternateAddresses
    @ObservationIgnored private let saveAlternateAddresses: SaveAlternateAddresses

    public init(
        load: @escaping Load,
        save: @escaping Save,
        loadLiveStreamFormat: @escaping LoadLiveStreamFormat = { _ in nil },
        saveLiveStreamFormat: @escaping SaveLiveStreamFormat = { _, _ in },
        loadAlternateAddresses: @escaping LoadAlternateAddresses = { _ in nil },
        saveAlternateAddresses: @escaping SaveAlternateAddresses = { _, _ in }
    ) {
        self.load = load
        self.save = save
        self.loadLiveStreamFormat = loadLiveStreamFormat
        self.saveLiveStreamFormat = saveLiveStreamFormat
        self.loadAlternateAddresses = loadAlternateAddresses
        self.saveAlternateAddresses = saveAlternateAddresses
    }

    /// Nil when extra guides do not apply to the account.
    public func entries(accountID: String) -> [Entry]? {
        _ = revision
        return load(accountID)
    }

    /// Nil when the account is not an Xtream IPTV provider.
    public func liveStreamFormat(accountID: String) -> IPTVCredential.LiveStreamFormat? {
        _ = revision
        return loadLiveStreamFormat(accountID)
    }

    @discardableResult
    public func setLiveStreamFormat(_ format: IPTVCredential.LiveStreamFormat, accountID: String) -> Bool {
        guard liveStreamFormat(accountID: accountID) != nil else { return false }
        do {
            try saveLiveStreamFormat(accountID, format)
            issue = nil
            revision += 1
            return true
        } catch {
            return fail(.couldNotSave)
        }
    }

    /// Nil when the account is not an Xtream IPTV provider.
    public func alternateAddresses(accountID: String) -> [URL]? {
        _ = revision
        return loadAlternateAddresses(accountID)
    }

    @discardableResult
    public func addAlternateAddress(_ address: String, accountID: String) -> Bool {
        guard let current = alternateAddresses(accountID: accountID) else { return false }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let candidate = URL(string: trimmed),
              let normalized = try? IPTVCredential.normalizedXtreamAddress(candidate) else {
            return failAlternateAddress(.invalidAddress)
        }
        guard !current.contains(where: { IPTVCredential.sameOrigin($0, normalized) && $0.path == normalized.path }) else {
            return failAlternateAddress(.duplicate)
        }
        guard current.count < Self.maximumAlternateAddresses else {
            return failAlternateAddress(.tooMany)
        }
        do {
            try saveAlternateAddresses(accountID, current + [normalized])
            revision += 1
            if let updated = loadAlternateAddresses(accountID), updated.count == current.count {
                return failAlternateAddress(.duplicate)
            }
            alternateAddressIssue = nil
            return true
        } catch {
            return failAlternateAddress(.couldNotSave)
        }
    }

    @discardableResult
    public func removeAlternateAddress(_ url: URL, accountID: String) -> Bool {
        guard let current = alternateAddresses(accountID: accountID) else { return false }
        do {
            try saveAlternateAddresses(accountID, current.filter { $0 != url })
            alternateAddressIssue = nil
            revision += 1
            return true
        } catch {
            return failAlternateAddress(.couldNotSave)
        }
    }

    public func clearAlternateAddressIssue() { alternateAddressIssue = nil }

    private func failAlternateAddress(_ issue: AlternateAddressIssue) -> Bool {
        alternateAddressIssue = issue
        return false
    }

    /// Adds the guide at `address`. The address is trimmed; only http and https web addresses are accepted.
    @discardableResult
    public func add(address: String, accountID: String) -> Bool {
        guard let current = entries(accountID: accountID) else { return false }
        guard let url = LiveTVPlaylistSource.sourceURL(from: address) else { return fail(.invalidAddress) }
        guard !current.contains(where: { $0.url == url }) else { return fail(.duplicate) }
        guard current.count < Self.maximumGuides else { return fail(.tooMany) }
        return commit(current.map(\.url) + [url], accountID: accountID)
    }

    @discardableResult
    public func remove(_ url: URL, accountID: String) -> Bool {
        guard let current = entries(accountID: accountID) else { return false }
        return commit(current.map(\.url).filter { $0 != url }, accountID: accountID)
    }

    public func clearIssue() { issue = nil }

    public func refresh() { revision += 1 }

    private func commit(_ urls: [URL], accountID: String) -> Bool {
        do {
            try save(accountID, urls)
            issue = nil
            revision += 1
            return true
        } catch {
            return fail(.couldNotSave)
        }
    }

    private func fail(_ issue: Issue) -> Bool {
        self.issue = issue
        return false
    }
}
