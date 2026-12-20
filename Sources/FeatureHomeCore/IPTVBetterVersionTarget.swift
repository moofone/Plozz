import CoreModels
import Foundation

/// The quality an IPTV stream is compared with before offering "Request a better
/// version", mirroring the household's Radarr/Sonarr profiles: a movie wants 4K with
/// lossless/object audio, an episode wants 1080p with 5.1 or more channels.
/// Pure: facts in, verdict out. Missing facts are `unknown`, never guessed.
public struct IPTVBetterVersionTarget: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        case belowTarget
        case meetsTarget
        case unknown
    }

    public let kind: MediaItemKind

    /// Movies and episodes only.
    public init?(kind: MediaItemKind) {
        guard kind == .movie || kind == .episode else { return nil }
        self.kind = kind
    }

    /// Same tier cut-offs as the technical badges (cropped widescreen counts by width).
    private static let minimumLines4K = 2000
    private static let minimumLines1080p = 1000
    private static let surroundChannels = 6

    public func assess(_ info: MediaSourceMetadata?) -> Verdict {
        let video = assessVideo(info?.video)
        let audio = kind == .movie
            ? Self.assessLosslessAudio(info?.audio)
            : Self.assessSurround(info?.audio)
        if video == .belowTarget || audio == .belowTarget { return .belowTarget }
        return video == .meetsTarget && audio == .meetsTarget ? .meetsTarget : .unknown
    }

    /// Whether the facts state a resolution (the only thing that skips the probe).
    public static func hasResolution(_ info: MediaSourceMetadata?) -> Bool {
        PlaybackDiagnostics.effectiveResolutionLines(width: info?.video?.width, height: info?.video?.height) != nil
    }

    private func assessVideo(_ stream: MediaSourceMetadata.VideoStream?) -> Verdict {
        guard let lines = PlaybackDiagnostics.effectiveResolutionLines(width: stream?.width, height: stream?.height)
        else { return .unknown }
        let minimum = kind == .movie ? Self.minimumLines4K : Self.minimumLines1080p
        return lines < minimum ? .belowTarget : .meetsTarget
    }

    private static func assessSurround(_ stream: MediaSourceMetadata.AudioStream?) -> Verdict {
        guard let channels = stream?.channels, channels > 0 else { return .unknown }
        return channels < surroundChannels ? .belowTarget : .meetsTarget
    }

    private static func assessLosslessAudio(_ stream: MediaSourceMetadata.AudioStream?) -> Verdict {
        guard let stream else { return .unknown }
        let codec = PlaybackDiagnostics.friendlyCodecName(stream.codec)
        let tokens = [codec, stream.profile].compactMap { $0 }.joined(separator: " ").lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let text = tokens.joined()
        let atmos = text.contains("atmos") || tokens.contains("joc")
        let trueHD = codec == "Dolby TrueHD"
        let dtsX = text.contains("dtsx")
        let masterAudio = codec == "DTS-HD MA" || text.contains("dtshdma") || text.contains("masteraudio")
            || ((codec == "DTS" || codec == "DTS-HD") && tokens.contains("ma"))
        if atmos || trueHD || dtsX || masterAudio { return .meetsTarget }
        switch codec {
        case "AAC", "Dolby Digital", "Dolby Digital+", "Opus", "MP3", "MP2", "Vorbis":
            return .belowTarget
        case "DTS":
            // A bare DTS codec with no profile may still be a DTS-HD MA file.
            return stream.profile == nil ? .unknown : .belowTarget
        default:
            // DTS-HD without a stated profile, PCM, FLAC, ALAC, or nothing: not guessed.
            return .unknown
        }
    }

    // MARK: Display text (verbatim file facts; never localized content)

    /// "1080p · SDR · H.264 · AAC 2.0" from only the known facts; nil when none are known.
    public static func streamSummary(_ info: MediaSourceMetadata?) -> String? {
        var parts: [String] = []
        if let lines = PlaybackDiagnostics.effectiveResolutionLines(width: info?.video?.width, height: info?.video?.height) {
            parts.append(tier(lines))
        }
        if let range = SourceDynamicRange.providerHint(from: info) {
            parts.append(label(range))
        }
        if let codec = PlaybackDiagnostics.friendlyCodecName(info?.video?.codec) { parts.append(codec) }
        if let audio = audioLabel(info?.audio) { parts.append(audio) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func tier(_ lines: Int) -> String {
        switch lines {
        case 4320...: "8K"
        case 2000..<4320: "4K"
        case 1440..<2000: "1440p"
        case 1000..<1440: "1080p"
        case 700..<1000: "720p"
        case 480..<700: "480p"
        default: "SD"
        }
    }

    private static func label(_ range: SourceDynamicRange) -> String {  // l10n:content — dynamic-range format names (SDR, HDR10, Dolby Vision), never translated
        switch range {
        case .sdr: "SDR"
        case .hlg: "HLG"
        case .hdr10: "HDR10"
        case .hdr10Plus: "HDR10+"
        case .dolbyVision: "Dolby Vision"
        }
    }

    private static func audioLabel(_ stream: MediaSourceMetadata.AudioStream?) -> String? {
        guard let stream else { return nil }
        let isAtmos = stream.profile?.localizedCaseInsensitiveContains("atmos") == true
        var name = isAtmos ? "Atmos" : PlaybackDiagnostics.friendlyCodecName(stream.codec)
        if let profile = stream.profile, !isAtmos, name == "DTS" || name == "DTS-HD" {
            let lower = profile.lowercased()
            if lower.contains("dts:x") || lower.contains("dts-x") { name = "DTS:X" }
            else if lower.contains("ma") || lower.contains("master") { name = "DTS-HD MA" }
        }
        let channels = stream.channels.flatMap { $0 > 0 ? channelLayout($0) : nil }
        let parts = [name, channels].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func channelLayout(_ channels: Int) -> String {
        switch channels {
        case 1: "1.0"
        case 2: "2.0"
        case 6: "5.1"
        case 8: "7.1"
        default: "\(channels)ch"
        }
    }
}
