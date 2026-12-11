import Foundation

/// What playback learned about a file from the engine that opened it: the picture's real dimensions and dynamic
/// range, the playing audio track and every audio track's language. A provider whose source does not describe its
/// files keeps these (``PlayedStreamFactsRecording``), so the title shows them the next time without being played.
public struct PlayedStreamFacts: Codable, Hashable, Sendable {
    public var probe: ProbedStreamFacts
    /// The playing audio track's language.
    public var audioLanguage: String?
    /// Every audio track's language, in track order, once each and without "undetermined".
    public var audioLanguages: [String]

    public init(probe: ProbedStreamFacts, audioLanguage: String? = nil, audioLanguages: [String] = []) {
        self.probe = probe
        self.audioLanguage = Self.language(audioLanguage)
        var seen = Set<String>()
        self.audioLanguages = audioLanguages.compactMap(Self.language).filter { seen.insert($0).inserted }
    }

    /// Nil until the engine knows the picture's dimensions: a range or an audio codec alone is not worth keeping.
    public init?(engine facts: EngineProbedSourceFacts, audioTracks: [MediaTrack]) {
        guard let width = facts.videoWidth, let height = facts.videoHeight, width > 0, height > 0 else { return nil }
        self.init(
            probe: ProbedStreamFacts(
                videoWidth: width,
                videoHeight: height,
                videoRangeType: facts.range.map(Self.rangeType),
                audioCodec: facts.audioCodec?.lowercased(),
                audioChannels: facts.audioChannels.flatMap { $0 > 0 ? $0 : nil },
                audioIsAtmos: facts.audioIsAtmos
            ),
            audioLanguage: facts.activeAudioTrack?.language,
            audioLanguages: audioTracks.filter { $0.kind == .audio }.compactMap(\.language)
        )
    }

    private static func language(_ raw: String?) -> String? {
        guard let code = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !code.isEmpty, !["und", "unk", "unknown", "zxx", "mis", "mul"].contains(code) else { return nil }
        return code
    }

    private static func rangeType(_ range: SourceDynamicRange) -> String {
        switch range {
        case .sdr: "SDR"
        case .hlg: "HLG"
        case .hdr10: "HDR10"
        case .hdr10Plus: "HDR10Plus"
        case .dolbyVision: "DOVI"
        }
    }
}

/// A provider whose source does not describe its files, such as an IPTV panel, keeps what playback learned about each
/// one and shows it with the title from then on.
public protocol PlayedStreamFactsRecording: Sendable {
    func recordPlayedStreamFacts(_ facts: PlayedStreamFacts, itemID: String) async
}

public extension MediaItem {
    /// The played file's own facts fill and correct what the provider listed; the picture's real size replaces a
    /// resolution only declared by the provider.
    func applyingPlayedStreamFacts(_ played: PlayedStreamFacts) -> MediaItem {
        var copy = applyingSupplementalStreamFacts(played.probe)
        guard var info = copy.mediaInfo else { return copy }
        if info.video?.width != nil || info.video?.height != nil { info.declaredResolution = nil }
        if info.audio != nil, info.audio?.language == nil { info.audio?.language = played.audioLanguage }
        if info.audioLanguages?.isEmpty != false, !played.audioLanguages.isEmpty {
            info.audioLanguages = played.audioLanguages
        }
        copy.mediaInfo = info
        return copy
    }
}
