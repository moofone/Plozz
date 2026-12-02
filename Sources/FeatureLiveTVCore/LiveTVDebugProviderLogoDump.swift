import Foundation
import ImageIO
import CryptoKit

/// TEMPORARY diagnostic (Debug builds only): saves the exact bytes of selected provider
/// channel logos so their original format and pixel size can be inspected.
/// Enabled with the launch argument `-PlozzDumpProviderLogos 1`. Writes to
/// `<tmp>/provider-logos/`. URLs are never written (they may carry credentials).
enum LiveTVDebugProviderLogoDump {
    #if DEBUG
    nonisolated(unsafe) private static var started = false
    nonisolated(unsafe) private static var largestExport = 0

    private static func exportMetadata(_ channels: [LiveTVPrototypeChannel]) {
        // Channel metadata for CA|/US| channels (no URLs, no headers): for offline logo-source matching.
        let meta: [[String: Any]] = channels.compactMap { channel in
            let head = channel.name.uppercased()
            let groups = channel.groups ?? [channel.category]
            let isCAUS = ([head] + groups.map { $0.uppercased() }).contains {
                $0.hasPrefix("CA") || $0.hasPrefix("US")
            }
            guard isCAUS else { return nil }
            return ["name": channel.name, "number": channel.number, "groups": groups,
                    "guideID": channel.guideID ?? NSNull(), "guideName": channel.guideName ?? NSNull(),
                    "country": channel.country ?? NSNull(), "language": channel.language ?? NSNull(),
                    "hasLogo": channel.logoURL != nil, "source": channel.source.rawValue,
                    "logoKey": channel.logoURL.map { url in SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() } ?? NSNull()]
        }
        let metaDir = FileManager.default.temporaryDirectory.appendingPathComponent("provider-logos", isDirectory: true)
        try? FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
        if let json = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? json.write(to: metaDir.appendingPathComponent("channels-ca-us.json"))
        }
    }

    static func runIfRequested(_ channels: [LiveTVPrototypeChannel]) {
        guard UserDefaults.standard.bool(forKey: "PlozzDumpProviderLogos"), !channels.isEmpty else { return }
        // The lineup arrives in pages: re-export metadata whenever a larger lineup arrives.
        if channels.count > largestExport {
            largestExport = channels.count
            exportMetadata(channels)
        }
        guard !started else { return }
        let wanted = ["CTV", "CBC", "GLOBAL"]
        var picked: [(name: String, url: URL, streamHost: String?)] = []
        var perTerm: [String: Int] = [:]
        for channel in channels {
            guard let url = channel.logoURL else { continue }
            let upper = channel.name.uppercased()
            guard upper.hasPrefix("CA"), let term = wanted.first(where: { upper.contains($0) }),
                  perTerm[term, default: 0] < 6 else { continue }
            perTerm[term, default: 0] += 1
            picked.append((channel.name, url, channel.streamURL?.host))
        }
        guard !picked.isEmpty else { return }
        started = true
        Task.detached(priority: .utility) {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("provider-logos", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var index: [[String: Any]] = []
            for item in picked {
                var row: [String: Any] = ["name": item.name, "logoHostIsStreamHost": item.url.host == item.streamHost]
                do {
                    let (data, response) = try await URLSession.shared.data(from: item.url)
                    let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
                    let ext = fileExtension(data: data, contentType: type)
                    let safe = item.name.map { $0.isLetter || $0.isNumber ? $0 : "_" }
                    let file = String(safe) + "." + ext
                    try data.write(to: dir.appendingPathComponent(file))
                    row["file"] = file
                    row["bytes"] = data.count
                    row["contentType"] = type
                    if let source = CGImageSourceCreateWithData(data as CFData, nil),
                       let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                        row["pixelWidth"] = props[kCGImagePropertyPixelWidth] ?? NSNull()
                        row["pixelHeight"] = props[kCGImagePropertyPixelHeight] ?? NSNull()
                    }
                } catch {
                    row["error"] = String(describing: type(of: error))
                }
                index.append(row)
            }
            if let json = try? JSONSerialization.data(withJSONObject: index, options: [.prettyPrinted, .sortedKeys]) {
                try? json.write(to: dir.appendingPathComponent("index.json"))
            }
        }
    }

    private static func fileExtension(data: Data, contentType: String) -> String {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if b.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if contentType.contains("svg") || String(decoding: data.prefix(256), as: UTF8.self).contains("<svg") { return "svg" }
        return "bin"
    }
    #else
    static func runIfRequested(_ channels: [LiveTVPrototypeChannel]) {}
    #endif
}
