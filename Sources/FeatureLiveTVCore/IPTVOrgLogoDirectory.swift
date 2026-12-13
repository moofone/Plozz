import Foundation
import MetadataKit

/// One verified iptv-org channel identity and its source links/artwork.
struct IPTVOrgLogoRecord: Decodable, Sendable {
    let channelID: String
    let qid: String?
    let tmdbNetworkID: Int?
    let commonsFile: String?
    let logoURL: URL
    let width: Int?
    let height: Int?
    var url: URL? {
        if logoURL.pathExtension.lowercased() == "svg" {
            return WikidataLogoDirectory.imageURL(file: logoURL.lastPathComponent)
        }
        return logoURL
    }
    var size: LiveTVLogoSize? {
        if logoURL.pathExtension.lowercased() == "svg" { return .vector }
        guard let width, let height else { return nil }
        return .raster(width: width, height: height)
    }
}

/// Small, immutable station-ID index generated from the local iptv-org and Wikidata snapshots.
public struct IPTVOrgLogoDirectory: Sendable {
    private let records: [String: IPTVOrgLogoRecord]
    private let rejectedURLs: Set<URL>

    init(records: [IPTVOrgLogoRecord], rejectedURLs: Set<URL> = []) {
        self.records = Dictionary(records.map { ($0.channelID.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        self.rejectedURLs = rejectedURLs
    }

    public static let bundled: IPTVOrgLogoDirectory = {
        guard let url = Bundle.module.url(forResource: "iptv-org-logos", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([IPTVOrgLogoRecord].self, from: data) else {
            return IPTVOrgLogoDirectory(records: [])
        }
        return IPTVOrgLogoDirectory(records: records)
    }()

    func logo(for station: IPTVOrgStationID) -> IPTVOrgLogoRecord? {
        records[station.rawValue.lowercased()] ?? records[station.channelID.lowercased()]
    }
    func isRejected(_ url: URL) -> Bool { rejectedURLs.contains(url) }
}
