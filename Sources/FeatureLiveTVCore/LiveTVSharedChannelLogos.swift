import Foundation

/// Finds artwork a provider reuses across unrelated channels: a country flag
/// on every channel of a region, one emblem on a whole package.
///
/// Such an image says nothing about the channel, so the channel is better
/// served by a library logo or its name. Artwork shared by feeds of one brand
/// (every regional feed of a network) still identifies them and is kept.
enum LiveTVSharedChannelLogos {
    /// Fewer channels than this may be one station's feeds.
    static let minimumChannels = 20
    static let sampleSize = 40
    /// The share of sampled channels that must begin with a different word.
    static let minimumDistinctShare = 0.4

    static func nonIdentifying(in channels: [LiveTVPrototypeChannel]) -> Set<URL> {
        var groups: [URL: [Int]] = [:]
        for (index, channel) in channels.enumerated() where channel.source == .iptv {
            if let url = channel.logoURL { groups[url, default: []].append(index) }
        }
        var result = Set<URL>()
        for (url, members) in groups where members.count >= minimumChannels {
            // An even sample: providers list a brand's feeds together, so the
            // first rows of a mixed group can all belong to one brand.
            let step = max(1, members.count / sampleSize)
            let sample = stride(from: 0, to: members.count, by: step).prefix(sampleSize).map { channels[members[$0]].name }
            let words = Set(sample.map(firstWord))
            if Double(words.count) >= Double(sample.count) * minimumDistinctShare { result.insert(url) }
        }
        return result
    }

    /// The first word of the station's name, without annotations, case or digits.
    private static func firstWord(_ name: String) -> String {
        let text = LiveTVChannelNameInterpretation(name).stationText
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(text.drop { !$0.isLetter }.prefix { $0.isLetter })
    }
}
