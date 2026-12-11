import CoreModels
import Foundation

/// An explicit Radarr/Sonarr destination for one Seerr request: the server,
/// quality profile and (optionally) root folder Seerr forwards to the *arr.
///
/// Quality rules such as "1080p or better, prefer French" live in the *arr
/// quality profile, so they also apply to requests made from Seerr's own web
/// UI. Plozz only chooses which profile a request uses.
///
/// Options are bound to the Seerr server they were read from. Server and
/// profile IDs are server-local, so a request sent to another Seerr connection
/// is refused rather than silently filed with unrelated IDs.
public struct SeerRequestOptions: Codable, Hashable, Sendable {
    /// The Seerr server whose `/service` catalog produced these IDs.
    public var seerServer: SeerServerIdentity
    /// Seerr's index for the Radarr/Sonarr server.
    public var serverID: Int
    /// The *arr quality profile ID.
    public var profileID: Int
    /// The *arr root folder. `nil` uses the server's default folder.
    public var rootFolder: String?
    /// Sonarr v3 language profile. `nil` uses the server default.
    public var languageProfileID: Int?

    public init(
        seerServer: SeerServerIdentity,
        serverID: Int,
        profileID: Int,
        rootFolder: String? = nil,
        languageProfileID: Int? = nil
    ) {
        self.seerServer = seerServer
        self.serverID = serverID
        self.profileID = profileID
        let trimmedFolder = rootFolder?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rootFolder = trimmedFolder?.isEmpty == false ? trimmedFolder : nil
        self.languageProfileID = languageProfileID
    }
}

/// One non-4K Radarr/Sonarr server Seerr can forward requests to, with the
/// quality profiles and root folders a request may choose from.
public struct SeerRequestDestination: Hashable, Sendable, Identifiable {
    public struct QualityProfile: Hashable, Sendable, Identifiable {
        public let id: Int
        /// Profile name exactly as configured in Radarr/Sonarr (server copy).
        public let name: String
    }

    public let seerServer: SeerServerIdentity
    /// Seerr's index for the Radarr/Sonarr server.
    public let id: Int
    public let name: String
    public let isDefault: Bool
    public let profiles: [QualityProfile]
    public let rootFolders: [String]
    public let defaultProfileID: Int?
    public let defaultRootFolder: String?
    public let defaultLanguageProfileID: Int?

    /// The server's profiles, for resolving a resolution or audio choice.
    public var qualityCatalog: MediaRequestQualityCatalog {
        MediaRequestQualityCatalog(
            profiles: profiles.map { .init(id: $0.id, name: $0.name) },
            defaultProfileID: defaultProfileID
        )
    }

    /// Options requesting `profileID` on this server. Returns `nil` when the
    /// profile is not offered by the server.
    public func options(profileID: Int, rootFolder: String? = nil) -> SeerRequestOptions? {
        guard profiles.contains(where: { $0.id == profileID }) else { return nil }
        if let rootFolder, !rootFolders.contains(rootFolder) { return nil }
        return SeerRequestOptions(
            seerServer: seerServer,
            serverID: id,
            profileID: profileID,
            rootFolder: rootFolder ?? defaultRootFolder,
            languageProfileID: defaultLanguageProfileID
        )
    }
}

/// Why request destinations could not be listed.
public enum SeerRequestDestinationsResult: Equatable, Sendable {
    case available([SeerRequestDestination])
    /// The Seerr account may not choose a server or quality profile. Requests
    /// keep using the account's Seerr defaults.
    case notPermitted
    /// Seerr is not connected or the title kind cannot be requested.
    case unavailable
    case failed
}

/// Seerr permission bits relevant to request options (Overseerr/Jellyseerr
/// `Permission` enum).
enum SeerPermission {
    static let admin = 2
    static let manageRequests = 16
    static let requestAdvanced = 8192

    /// Whether a user with `permissions` may choose server, profile and folder.
    static func allowsRequestOptions(_ permissions: Int) -> Bool {
        permissions & (admin | manageRequests | requestAdvanced) != 0
    }
}

// MARK: - Wire models

/// `GET /api/v1/service/{radarr|sonarr}/{id}`.
struct SeerServiceServerDetails: Decodable {
    struct Profile: Decodable {
        var id: Int
        var name: String
    }

    struct RootFolder: Decodable {
        var path: String
    }

    var server: SeerServiceServer
    var profiles: [Profile]
    var rootFolders: [RootFolder]

    enum CodingKeys: String, CodingKey { case server, profiles, rootFolders }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        server = try c.decode(SeerServiceServer.self, forKey: .server)
        profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
        rootFolders = try c.decodeIfPresent([RootFolder].self, forKey: .rootFolders) ?? []
    }
}
