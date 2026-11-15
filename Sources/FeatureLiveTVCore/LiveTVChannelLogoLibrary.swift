import Foundation

/// The bundled channel logo index, read once on first use.
///
/// The index holds names and logo addresses only. A logo is fetched by the
/// shared artwork pipeline when a visible channel has no artwork of its own.
public actor LiveTVChannelLogoLibrary {
    public static let shared = LiveTVChannelLogoLibrary {
        Bundle.module.url(forResource: "ChannelLogoLibrary", withExtension: "bin").flatMap { try? Data(contentsOf: $0) }
    }

    private let load: @Sendable () -> Data?
    private var index: Task<LiveTVChannelLogoIndex, Never>?

    init(load: @escaping @Sendable () -> Data?) {
        self.load = load
    }

    /// The library's logo for a channel, or `nil` when no entry is certainly that channel.
    public func logoURL(guideID: String?, name: String, country: String? = nil) async -> URL? {
        let index = await index()
        return index.match(guideID: guideID, name: name, country: country).flatMap(index.logoURL)
    }

    private func index() async -> LiveTVChannelLogoIndex {
        if let index { return await index.value }
        let load = load
        let task = Task.detached(priority: .utility) {
            LiveTVChannelLogoIndex(entries: load().map(Self.entries) ?? [])
        }
        index = task
        return await task.value
    }

    /// Rows of `id, country, name, alternate names, logo URL`, raw-DEFLATE compressed.
    /// Unreadable data and malformed rows yield no entries rather than a failure.
    static func entries(from compressed: Data) -> [LiveTVChannelLogoIndex.Entry] {
        guard let data = try? (compressed as NSData).decompressed(using: .zlib) as Data,
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { row in
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 5, !fields[0].isEmpty, !fields[2].isEmpty,
                  let url = URL(string: String(fields[4])), url.scheme == "https" else { return nil }
            return .init(
                id: String(fields[0]), name: String(fields[2]),
                alternateNames: fields[3].split(separator: "\u{1F}").map(String.init),
                country: String(fields[1]), logoURL: url
            )
        }
    }
}
