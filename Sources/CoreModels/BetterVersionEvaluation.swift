import Foundation

public extension MediaSourceMetadata {
    var isDiscImage: Bool {
        MediaVersion.isDiscImageMetadata(container: container, fileName: fileName, name: nil)
    }
}

public extension MediaItem {
    /// Whether this item (or its selected/only version) represents a disc image (`.iso` / BDMV).
    var isDiscImage: Bool {
        if let selectedID = selectedVersionID,
           let matched = versions.first(where: { $0.id == selectedID || $0.playbackMediaSourceID == selectedID }) {
            return matched.isDiscImage
        }
        if mediaInfo?.isDiscImage == true { return true }
        if !versions.isEmpty, versions.allSatisfy(\.isDiscImage) { return true }
        return false
    }
}

/// Quality snapshot for either the currently playing stream (combining provider metadata with
/// live probed video/audio facts and observed bitrate) or a discovered playable alternative.
public struct PlaybackQualitySnapshot: Equatable, Sendable {
    public var sourceAccountID: String?
    public var itemID: String
    public var versionID: String?
    public var width: Int?
    public var height: Int?
    public var videoRange: String?
    public var isHDR: Bool
    public var isDolbyVision: Bool
    public var audioCodec: String?
    public var audioProfile: String?
    public var audioChannels: Int?
    public var isAtmos: Bool
    public var bitrateBps: Int?
    public var sizeBytes: Int64?
    public var isDiscImage: Bool

    public init(
        sourceAccountID: String? = nil,
        itemID: String = "",
        versionID: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        videoRange: String? = nil,
        isHDR: Bool = false,
        isDolbyVision: Bool = false,
        audioCodec: String? = nil,
        audioProfile: String? = nil,
        audioChannels: Int? = nil,
        isAtmos: Bool = false,
        bitrateBps: Int? = nil,
        sizeBytes: Int64? = nil,
        isDiscImage: Bool = false
    ) {
        self.sourceAccountID = sourceAccountID
        self.itemID = itemID
        self.versionID = versionID
        self.width = width
        self.height = height
        self.videoRange = videoRange
        self.isHDR = isHDR
        self.isDolbyVision = isDolbyVision
        self.audioCodec = audioCodec
        self.audioProfile = audioProfile
        self.audioChannels = audioChannels
        self.isAtmos = isAtmos
        self.bitrateBps = bitrateBps
        self.sizeBytes = sizeBytes
        self.isDiscImage = isDiscImage
    }

    public var effectiveResolutionLines: Int? {
        PlaybackDiagnostics.effectiveResolutionLines(width: width, height: height)
    }

    public var hasMeasuredQuality: Bool {
        effectiveResolutionLines != nil || audioCodec != nil || audioChannels != nil || bitrateBps != nil
    }

    /// Coarse audio quality tier for deterministic ranking (higher is better).
    public var audioRankTier: Int {
        if isAtmos || Self.matchesAudio(.dolbyAtmos, codec: audioCodec, profile: audioProfile) { return 6 }
        if Self.matchesAudio(.dtsX, codec: audioCodec, profile: audioProfile) { return 5 }
        if Self.matchesAudio(.trueHD, codec: audioCodec, profile: audioProfile) { return 4 }
        if Self.matchesAudio(.dtsHDMA, codec: audioCodec, profile: audioProfile) { return 4 }
        if (audioChannels ?? 0) >= 8 { return 3 }
        if (audioChannels ?? 0) >= 6 { return 2 }
        if audioCodec != nil || (audioChannels ?? 0) > 0 { return 1 }
        return 0
    }

    /// Technical summary shown verbatim beside a version or current stream (never localized).
    public var technicalSummary: String {
        var parts: [String] = []
        if let res = Self.resolutionTag(lines: effectiveResolutionLines) {
            parts.append(res)
        }
        if isDolbyVision {
            parts.append("Dolby Vision")
        } else if isHDR {
            parts.append("HDR")
        }
        if let audio = Self.audioTag(
            codec: audioCodec, profile: audioProfile, channels: audioChannels, isAtmos: isAtmos
        ) {
            parts.append(audio)
        }
        if let bitrateBps, bitrateBps >= 200_000 {
            let mbps = Double(bitrateBps) / 1_000_000.0
            let formatted = mbps >= 10
                ? String(format: "%.0f Mbps", mbps)
                : String(format: "%.1f Mbps", mbps)
            parts.append(formatted)
        }
        if isDiscImage {
            parts.append("ISO")
        }
        return parts.joined(separator: " · ")
    }

    public static func from(
        item: MediaItem,
        version: MediaVersion? = nil,
        sourceMetadata: MediaSourceMetadata? = nil,
        probedFacts: EngineProbedSourceFacts? = nil,
        liveTelemetry: EngineLiveTelemetry? = nil,
        observedBitrateBps: Int? = nil
    ) -> PlaybackQualitySnapshot {
        let metadata = version?.sourceMetadata ?? sourceMetadata ?? item.mediaInfo
        let videoStream = metadata?.video
        let audioStream = probedFacts?.activeAudioTrack ?? metadata?.audio

        let width = probedFacts?.videoWidth ?? version?.width ?? videoStream?.width
        let height = probedFacts?.videoHeight ?? version?.height ?? videoStream?.height

        let rangeToken = probedFacts?.range.map(Self.rangeToken(for:))
            ?? version?.videoRange
            ?? videoStream?.videoRangeType
            ?? videoStream?.videoRange
        let loweredRange = rangeToken?.lowercased() ?? ""
        let isDolbyVision = probedFacts?.range == .dolbyVision
            || loweredRange.contains("dovi")
            || loweredRange.contains("dolby")
            || videoStream?.dolbyVisionProfile != nil
        let isHDR = isDolbyVision
            || (probedFacts?.range != nil && probedFacts?.range != .sdr)
            || (!loweredRange.isEmpty && loweredRange != "sdr" && loweredRange != "unknown")

        let audioCodec = probedFacts?.audioCodec ?? audioStream?.codec ?? version?.audioCodec
        let audioProfile = audioStream?.profile ?? version?.audioProfile
        let audioChannels = probedFacts?.audioChannels ?? audioStream?.channels ?? version?.audioChannels
        let isAtmos = probedFacts?.audioIsAtmos == true
            || Self.matchesAudio(.dolbyAtmos, codec: audioCodec, profile: audioProfile)

        let liveEngineBitrate: Int? = {
            let candidates: [Double?] = [
                liveTelemetry?.statistics?.averageBitrate,
                liveTelemetry?.statistics?.recentBitrate,
                liveTelemetry?.observedBitrate,
                liveTelemetry?.statistics?.deliveryBitrate
            ]
            for value in candidates {
                if let value, value.isFinite, value > 0 { return Int(value) }
            }
            return nil
        }()

        let declaredBitrate = version?.bitrate ?? metadata?.bitrate ?? videoStream?.bitrate
        let bitrateBps: Int? = {
            if let declaredBitrate, declaredBitrate > 0 { return declaredBitrate }
            if let liveEngineBitrate, liveEngineBitrate > 0 { return liveEngineBitrate }
            if let observedBitrateBps, observedBitrateBps > 0 { return observedBitrateBps }
            return nil
        }()

        let isDiscImage = version?.isDiscImage == true || item.isDiscImage

        return PlaybackQualitySnapshot(
            sourceAccountID: version?.sourceAccountID ?? item.sourceAccountID,
            itemID: version?.sourceItemID ?? item.id,
            versionID: version?.playbackMediaSourceID ?? version?.id ?? item.selectedVersionID,
            width: width,
            height: height,
            videoRange: rangeToken,
            isHDR: isHDR,
            isDolbyVision: isDolbyVision,
            audioCodec: audioCodec,
            audioProfile: audioProfile,
            audioChannels: audioChannels,
            isAtmos: isAtmos,
            bitrateBps: bitrateBps,
            sizeBytes: version?.sizeBytes ?? metadata?.fileSizeBytes,
            isDiscImage: isDiscImage
        )
    }

    public func satisfies(_ target: BetterVersionQualityTarget) -> Bool {
        if target.excludeDiscImages && isDiscImage { return false }
        if let minLines = target.minimumResolutionLines {
            guard let lines = effectiveResolutionLines, lines >= minLines else { return false }
        }
        if target.audio != .bestAvailable {
            guard Self.matchesAudio(target.audio, codec: audioCodec, profile: audioProfile)
                    || (target.audio == .dolbyAtmos && isAtmos)
            else { return false }
        }
        return true
    }

    static func matchesAudio(_ wanted: MediaRequestAudio, codec: String?, profile: String?) -> Bool {
        let friendly = PlaybackDiagnostics.friendlyCodecName(codec)
        let tokens = [friendly, codec, profile]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
        let joined = tokens.joined()
        switch wanted {
        case .bestAvailable:
            return true
        case .dolbyAtmos:
            return joined.contains("atmos") || tokens.contains("joc")
        case .trueHD:
            return joined.contains("truehd")
        case .dtsX:
            return joined.contains("dtsx")
        case .dtsHDMA:
            return joined.contains("dtshdma") || joined.contains("dtshdmasteraudio")
                || joined.contains("dcama") || joined.contains("dtsma")
                || (friendly == "DTS" && (tokens.contains("ma") || joined.contains("masteraudio")))
        }
    }

    private static func rangeToken(for range: SourceDynamicRange) -> String {
        switch range {
        case .sdr: "SDR"
        case .hdr10: "HDR10"
        case .hdr10Plus: "HDR10+"
        case .hlg: "HLG"
        case .dolbyVision: "DOVI"
        }
    }

    private static func resolutionTag(lines: Int?) -> String? {
        guard let lines else { return nil }
        switch lines {
        case 4320...: return "8K"
        case 2000..<4320: return "4K"
        case 1400..<2000: return "1440p"
        case 1000..<1400: return "1080p"
        case 700..<1000: return "720p"
        case 440..<700: return "480p"
        case 1..<440: return "SD"
        default: return nil
        }
    }

    private static func audioTag(codec: String?, profile: String?, channels: Int?, isAtmos: Bool) -> String? {
        if isAtmos || matchesAudio(.dolbyAtmos, codec: codec, profile: profile) { return "Dolby Atmos" }
        if matchesAudio(.dtsX, codec: codec, profile: profile) { return "DTS:X" }
        if matchesAudio(.trueHD, codec: codec, profile: profile) { return "TrueHD" }
        if matchesAudio(.dtsHDMA, codec: codec, profile: profile) { return "DTS-HD MA" }
        if let channels, channels >= 8 { return "7.1" }
        if let channels, channels >= 6 { return "5.1" }
        if let friendly = PlaybackDiagnostics.friendlyCodecName(codec) { return friendly }
        if let channels, channels == 2 { return "Stereo" }
        return nil
    }
}

/// Raw playable candidate fed into ``BetterVersionRanker``.
public struct BetterVersionPlayableInput: Equatable, Sendable {
    public var accountID: String
    public var accountName: String   // l10n:content — server or NAS display name
    public var providerKind: ProviderKind
    public var item: MediaItem
    public var version: MediaVersion?
    public var quality: PlaybackQualitySnapshot

    public init(
        accountID: String,
        accountName: String,
        providerKind: ProviderKind,
        item: MediaItem,
        version: MediaVersion? = nil,
        quality: PlaybackQualitySnapshot? = nil
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.providerKind = providerKind
        self.item = item
        self.version = version
        self.quality = quality ?? PlaybackQualitySnapshot.from(item: item, version: version)
    }
}

/// Raw request or upgrade-search option (Seerr or Radarr/Sonarr) fed into ``BetterVersionRanker``.
public struct BetterVersionRequestInput: Equatable, Sendable {
    public enum Channel: Equatable, Sendable {
        case seer(
            tmdbID: Int,
            mediaType: String,
            serverName: String?,
            availability: MediaAvailabilityStatus
        )
        case arrUpgrade(
            managerID: String,
            managerName: String,
            item: MediaItem
        )
    }

    public var channel: Channel
    public var video: MediaRequestVideo
    public var audio: MediaRequestAudio
    public var replacesExisting: Bool

    public init(
        channel: Channel,
        video: MediaRequestVideo,
        audio: MediaRequestAudio,
        replacesExisting: Bool
    ) {
        self.channel = channel
        self.video = video
        self.audio = audio
        self.replacesExisting = replacesExisting
    }
}

/// A single actionable better-version option displayed in the countdown prompt or Info dialog.
public struct BetterVersionCandidate: Identifiable, Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case playCopy(
            accountID: String,
            providerKind: ProviderKind,
            item: MediaItem,
            versionID: String?
        )
        case requestSeer(
            tmdbID: Int,
            mediaType: String,
            video: MediaRequestVideo,
            audio: MediaRequestAudio,
            replacesExisting: Bool
        )
        case triggerArrUpgrade(
            managerID: String,
            item: MediaItem,
            replacesExisting: Bool
        )
    }

    public let id: String
    public let sourceGroupID: String
    public let sourceDisplayName: String   // l10n:content — server, NAS, or service brand name
    public let qualitySummary: String      // l10n:content — technical format/bitrate summary
    public let detailReason: LocalizedStringResource
    public let action: Action
    public let replacesExisting: Bool
    public let meetsTarget: Bool
    public let rankScore: Int

    public init(
        id: String,
        sourceGroupID: String,
        sourceDisplayName: String,
        qualitySummary: String,
        detailReason: LocalizedStringResource,
        action: Action,
        replacesExisting: Bool,
        meetsTarget: Bool,
        rankScore: Int
    ) {
        self.id = id
        self.sourceGroupID = sourceGroupID
        self.sourceDisplayName = sourceDisplayName
        self.qualitySummary = qualitySummary
        self.detailReason = detailReason
        self.action = action
        self.replacesExisting = replacesExisting
        self.meetsTarget = meetsTarget
        self.rankScore = rankScore
    }

    public var isPlayableNow: Bool {
        if case .playCopy = action { return true }
        return false
    }
}

/// Grouped options per source (top 1-2 per server/NAS, plus Seerr / upgrade manager).
public struct BetterVersionSourceGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String   // l10n:content — server, NAS, or service brand name
    public let candidates: [BetterVersionCandidate]

    public init(id: String, displayName: String, candidates: [BetterVersionCandidate]) {
        self.id = id
        self.displayName = displayName
        self.candidates = candidates
    }
}

/// Complete ranked result of a concurrent post-play or on-demand better-version search.
public struct BetterVersionDiscoveryResult: Equatable, Sendable {
    public let currentQuality: PlaybackQualitySnapshot
    public let target: BetterVersionQualityTarget
    public let groups: [BetterVersionSourceGroup]
    public let timedOut: Bool
    public let searchedSourceCount: Int

    public init(
        currentQuality: PlaybackQualitySnapshot,
        target: BetterVersionQualityTarget,
        groups: [BetterVersionSourceGroup],
        timedOut: Bool = false,
        searchedSourceCount: Int = 0
    ) {
        self.currentQuality = currentQuality
        self.target = target
        self.groups = groups
        self.timedOut = timedOut
        self.searchedSourceCount = searchedSourceCount
    }

    public var candidates: [BetterVersionCandidate] {
        groups.flatMap(\.candidates)
    }

    public var hasBetterOptions: Bool {
        !candidates.isEmpty
    }
}

/// Pure, deterministic evaluator that compares discovered playable copies and request/upgrade
/// options against the active playback stream and the viewer's Movie/TV quality target.
public enum BetterVersionRanker {
    /// Minimum relative bitrate increase (35%) and absolute increase (2 Mbps) required before
    /// bitrate alone promotes an otherwise equivalent resolution/HDR/audio copy.
    public static let minimumBitrateRatio = 1.35
    public static let minimumBitrateDeltaBps = 2_000_000

    public static func evaluate(
        current: PlaybackQualitySnapshot,
        playable: [BetterVersionPlayableInput],
        requests: [BetterVersionRequestInput],
        target: BetterVersionQualityTarget,
        capabilities: MediaCapabilities = .default,
        maxOptionsPerSource: Int = 2,
        timedOut: Bool = false,
        searchedSourceCount: Int = 0
    ) -> BetterVersionDiscoveryResult {
        let cap = max(1, maxOptionsPerSource)
        let currentScore = score(current, target: target, capabilities: capabilities)
        let currentMeetsTarget = current.satisfies(target)

        // Filter & score playable candidates, then keep top `cap` per source account.
        var groupedPlayable: [String: (name: String, items: [BetterVersionCandidate])] = [:]
        var seenCandidateIDs = Set<String>()

        for input in playable {
            guard !input.item.opensExternalSource, input.version?.isExternalSource != true else { continue }
            if isSameStream(current, candidate: input.quality) { continue }
            if target.excludeDiscImages && input.quality.isDiscImage { continue }

            let candidateScore = score(input.quality, target: target, capabilities: capabilities)
            guard let reason = improvementReason(
                current: current,
                candidate: input.quality,
                currentScore: currentScore,
                candidateScore: candidateScore,
                target: target,
                capabilities: capabilities
            ) else { continue }

            let versionID = input.version?.playbackMediaSourceID ?? input.version?.id ?? input.item.selectedVersionID
            let id = "play:\(input.accountID):\(input.item.id):\(versionID ?? "default")"
            guard seenCandidateIDs.insert(id).inserted else { continue }

            var summary = input.quality.technicalSummary
            if summary.isEmpty {
                summary = input.version?.name ?? input.version?.fileName ?? input.accountName
            }

            let candidate = BetterVersionCandidate(
                id: id,
                sourceGroupID: "account:\(input.accountID)",
                sourceDisplayName: input.accountName,
                qualitySummary: summary,
                detailReason: reason,
                action: .playCopy(
                    accountID: input.accountID,
                    providerKind: input.providerKind,
                    item: input.item,
                    versionID: versionID
                ),
                replacesExisting: false,
                meetsTarget: input.quality.satisfies(target),
                rankScore: candidateScore
            )

            var entry = groupedPlayable[candidate.sourceGroupID] ?? (input.accountName, [])
            entry.items.append(candidate)
            groupedPlayable[candidate.sourceGroupID] = entry
        }

        var groups: [BetterVersionSourceGroup] = groupedPlayable.map { groupID, value in
            let top = value.items
                .sorted { lhs, rhs in
                    if lhs.meetsTarget != rhs.meetsTarget { return lhs.meetsTarget }
                    if lhs.rankScore != rhs.rankScore { return lhs.rankScore > rhs.rankScore }
                    return lhs.id < rhs.id
                }
                .prefix(cap)
            return BetterVersionSourceGroup(id: groupID, displayName: value.name, candidates: Array(top))
        }
        .sorted { lhs, rhs in
            let leftTop = lhs.candidates.first?.rankScore ?? 0
            let rightTop = rhs.candidates.first?.rankScore ?? 0
            if leftTop != rightTop { return leftTop > rightTop }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }

        // Include Seerr / Radarr / Sonarr options when current stream does not already meet the
        // viewer's target (or when current quality is unknown / an excluded disc image).
        let shouldOfferRequests = !currentMeetsTarget
            || (target.excludeDiscImages && current.isDiscImage)
            || !current.hasMeasuredQuality

        if shouldOfferRequests {
            for request in requests {
                let targetSummary = requestSummary(video: request.video, audio: request.audio)
                switch request.channel {
                case let .seer(tmdbID, mediaType, serverName, availability):
                    // Skip if Seerr already reports it fully available and this isn't an explicit replacement.
                    if availability == .available && !request.replacesExisting { continue }
                    let id = "seer:\(mediaType):\(tmdbID):\(request.video.rawValue):\(request.audio.rawValue)"
                    guard seenCandidateIDs.insert(id).inserted else { continue }
                    let displayName = (serverName?.isEmpty == false ? serverName! : "Seerr")
                    let reason: LocalizedStringResource = request.replacesExisting
                        ? "Request replacement via Seerr"
                        : "Request via Seerr"
                    let candidate = BetterVersionCandidate(
                        id: id,
                        sourceGroupID: "seer",
                        sourceDisplayName: displayName,
                        qualitySummary: targetSummary,
                        detailReason: reason,
                        action: .requestSeer(
                            tmdbID: tmdbID,
                            mediaType: mediaType,
                            video: request.video,
                            audio: request.audio,
                            replacesExisting: request.replacesExisting
                        ),
                        replacesExisting: request.replacesExisting,
                        meetsTarget: true,
                        rankScore: currentScore + 1
                    )
                    groups.append(BetterVersionSourceGroup(
                        id: "seer",
                        displayName: displayName,
                        candidates: [candidate]
                    ))

                case let .arrUpgrade(managerID, managerName, item):
                    let id = "arr:\(managerID):\(item.id)"
                    guard seenCandidateIDs.insert(id).inserted else { continue }
                    let candidate = BetterVersionCandidate(
                        id: id,
                        sourceGroupID: "arr:\(managerID)",
                        sourceDisplayName: managerName,
                        qualitySummary: targetSummary,
                        detailReason: "Replace existing lower-quality copy",
                        action: .triggerArrUpgrade(
                            managerID: managerID,
                            item: item,
                            replacesExisting: true
                        ),
                        replacesExisting: true,
                        meetsTarget: true,
                        rankScore: currentScore + 1
                    )
                    groups.append(BetterVersionSourceGroup(
                        id: "arr:\(managerID)",
                        displayName: managerName,
                        candidates: [candidate]
                    ))
                }
            }
        }

        return BetterVersionDiscoveryResult(
            currentQuality: current,
            target: target,
            groups: groups,
            timedOut: timedOut,
            searchedSourceCount: searchedSourceCount
        )
    }

    /// Computes a target-aware score for ranking copies against the viewer's Movie/TV preference.
    public static func score(
        _ snapshot: PlaybackQualitySnapshot,
        target: BetterVersionQualityTarget,
        capabilities: MediaCapabilities = .default
    ) -> Int {
        var total = 0
        if target.excludeDiscImages && snapshot.isDiscImage {
            total -= 50_000
        }

        if let lines = snapshot.effectiveResolutionLines {
            if let ceiling = target.targetCeilingLines, let minLines = target.minimumResolutionLines {
                // Viewer chose a capped target (e.g. 1080p for TV): hitting the target band
                // scores highest; overshooting far past the cap adds no upgrade pressure.
                if lines >= minLines && lines <= ceiling {
                    total += 12_000 + lines
                } else if lines > ceiling {
                    total += 11_000 + min(lines, ceiling)
                } else {
                    total += lines * 4
                }
            } else {
                total += lines * 5
            }
        }

        if target.preferHDR && snapshot.isHDR {
            if snapshot.isDolbyVision && capabilities.supportsDolbyVision {
                total += 4_500
            } else if capabilities.supportsHDR10 || capabilities.supportsDolbyVision {
                total += 3_500
            }
        }

        total += snapshot.audioRankTier * 1_500
        if target.audio != .bestAvailable {
            let audioMatches = PlaybackQualitySnapshot.matchesAudio(
                target.audio, codec: snapshot.audioCodec, profile: snapshot.audioProfile
            ) || (target.audio == .dolbyAtmos && snapshot.isAtmos)
            if audioMatches {
                total += 5_000
            }
        }

        if let bps = snapshot.bitrateBps, bps > 0 {
            total += min(bps / 100_000, 1_500)
        }
        return total
    }

    private static func isSameStream(
        _ current: PlaybackQualitySnapshot,
        candidate: PlaybackQualitySnapshot
    ) -> Bool {
        guard current.sourceAccountID == candidate.sourceAccountID,
              !current.itemID.isEmpty,
              current.itemID == candidate.itemID
        else { return false }
        if let curVer = current.versionID, let candVer = candidate.versionID {
            return curVer == candVer
        }
        return current.versionID == nil && candidate.versionID == nil
    }

    private static func improvementReason(
        current: PlaybackQualitySnapshot,
        candidate: PlaybackQualitySnapshot,
        currentScore: Int,
        candidateScore: Int,
        target: BetterVersionQualityTarget,
        capabilities: MediaCapabilities
    ) -> LocalizedStringResource? {
        // Non-ISO upgrade when currently playing a disc image.
        if target.excludeDiscImages && current.isDiscImage && !candidate.isDiscImage {
            return "Non-ISO copy available"
        }

        // If current already satisfies a capped target (e.g. TV target 1080p) and the candidate
        // only exceeds the cap (e.g. 4K) without meaningfully better audio/bitrate, do not nudge.
        let currentLines = current.effectiveResolutionLines ?? 0
        let candidateLines = candidate.effectiveResolutionLines ?? 0

        if let ceiling = target.targetCeilingLines,
           current.satisfies(target),
           candidateLines > ceiling,
           candidate.audioRankTier <= current.audioRankTier,
           !hasSignificantBitrateGain(current: current, candidate: candidate) {
            return nil
        }

        // Higher resolution toward or at target.
        let resolutionGain: Bool = {
            guard candidateLines > currentLines + 200 else { return false }
            if let ceiling = target.targetCeilingLines {
                // Only treat resolution jump as an upgrade when current is below the target floor.
                let minLines = target.minimumResolutionLines ?? 0
                return currentLines < minLines
            }
            return true
        }()
        if resolutionGain {
            return "Higher resolution available"
        }

        // Target audio match or materially better audio (e.g. Atmos/TrueHD over 5.1/stereo).
        let audioTargetGain = target.audio != .bestAvailable
            && !(PlaybackQualitySnapshot.matchesAudio(target.audio, codec: current.audioCodec, profile: current.audioProfile)
                 || (target.audio == .dolbyAtmos && current.isAtmos))
            && (PlaybackQualitySnapshot.matchesAudio(target.audio, codec: candidate.audioCodec, profile: candidate.audioProfile)
                || (target.audio == .dolbyAtmos && candidate.isAtmos))
        if audioTargetGain || (candidate.audioRankTier >= current.audioRankTier + 2 && candidateLines >= currentLines - 100) {
            return "Better audio available"
        }

        // HDR / Dolby Vision upgrade when preferred & supported by display.
        if target.preferHDR && candidateLines >= currentLines - 100 {
            let hdrSupported = capabilities.supportsHDR10 || capabilities.supportsDolbyVision
            if hdrSupported && !current.isHDR && candidate.isHDR {
                return "HDR version available"
            }
            if capabilities.supportsDolbyVision && !current.isDolbyVision && candidate.isDolbyVision {
                return "Dolby Vision available"
            }
        }

        // Substantially higher bitrate at comparable or better resolution (e.g. NAS vs IPTV).
        if candidateLines >= currentLines - 100 && hasSignificantBitrateGain(current: current, candidate: candidate) {
            return "Higher bitrate available"
        }

        // Fallback when current stream has no measured metadata yet (e.g. unprobed stream) and
        // candidate meets the viewer's target.
        if !current.hasMeasuredQuality && candidate.satisfies(target) && candidateScore > currentScore {
            return "Better quality available"
        }

        return nil
    }

    private static func hasSignificantBitrateGain(
        current: PlaybackQualitySnapshot,
        candidate: PlaybackQualitySnapshot
    ) -> Bool {
        guard let cur = current.bitrateBps, cur > 0,
              let cand = candidate.bitrateBps, cand > cur
        else { return false }
        let delta = cand - cur
        let ratio = Double(cand) / Double(cur)
        return delta >= minimumBitrateDeltaBps && ratio >= minimumBitrateRatio
    }

    private static func requestSummary(video: MediaRequestVideo, audio: MediaRequestAudio) -> String {
        var parts: [String] = []
        switch video {
        case .uhd4K: parts.append("4K")
        case .fullHD1080p: parts.append("1080p")
        case .hd720p: parts.append("720p")
        case .bestAvailable: parts.append("Best")
        }
        if let format = audio.formatName {
            parts.append(format)
        }
        return parts.joined(separator: " · ")
    }
}
