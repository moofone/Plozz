/// The request quality to compare with owned files, independent of playback
/// settings (such as a streaming bitrate limit) and manager upgrade policy.
public struct MediaUpgradeQualityTarget: Equatable, Sendable {
    public enum Assessment: Equatable, Sendable {
        case belowTarget
        case meetsTarget
        case unknown
    }

    /// `nil` when Best Available has no identifiable resolution.
    public let video: MediaRequestVideo?
    public let audio: MediaRequestAudio
    /// When `true`, `.iso` / disc-image copies do not satisfy the quality target.
    public let excludeDiscImages: Bool

    public init(
        video: MediaRequestVideo,
        audio: MediaRequestAudio,
        catalog: MediaRequestQualityCatalog? = nil,
        excludeDiscImages: Bool = false
    ) {
        self.audio = audio
        self.excludeDiscImages = excludeDiscImages
        if video != .bestAvailable {
            self.video = video
        } else if let catalog {
            // An audio pick can resolve to a named resolution even when the
            // default profile is generic. Never infer 4K from the list of choices.
            if case let .profile(profile) = catalog.resolve(video: video, audio: audio),
               let resolution = MediaRequestVideo.resolution(forProfileName: profile.name) {
                self.video = resolution
            } else {
                self.video = catalog.bestAvailableVideo
            }
        } else {
            self.video = nil
        }
    }

    /// Assesses only file evidence attached to the owned item and same-kind
    /// copies on accounts authorized for this viewer. Never compare a title's
    /// badges, another episode's metadata, or an inactive account's versions.
    public func assess(
        of item: MediaItem, additionalSources: [MediaSourceRef] = [], activeAccountIDs: Set<String>
    ) -> Assessment {
        guard item.locallyValidatedPlayableSource, !item.opensExternalSource,
              let accountID = item.sourceAccountID, activeAccountIDs.contains(accountID)
        else { return .unknown }
        let sources = (item.sources + additionalSources).filter {
            activeAccountIDs.contains($0.accountID)
                && ($0.kind == item.kind || ($0.kind == nil && $0.accountID == accountID && $0.itemID == item.id))
        }
        let files = item.versions + sources.flatMap(\.selectableVersions)
        let ownFiles = files.filter {
            ($0.sourceAccountID ?? accountID) == accountID && ($0.sourceItemID ?? item.id) == item.id
        }
        var accessible = files.filter { file in
            let owner = file.sourceAccountID ?? accountID
            let id = file.sourceItemID ?? item.id
            return (owner == accountID && id == item.id)
                || sources.contains { $0.accountID == owner && $0.itemID == id }
        }
        if ownFiles.isEmpty, item.mediaInfo != nil {
            accessible.append(.synthesized(from: item))
        }
        return assess(ofAccessibleCopies: accessible)
    }

    /// Compare only copies the current viewer can access. The caller scopes
    /// this inventory to the viewer and title; no source lookup is performed.
    /// One copy must meet all known targets on its own. Do not combine the
    /// resolution of one copy with the audio of another.
    public func assess<Copies: Sequence>(ofAccessibleCopies copies: Copies) -> Assessment
    where Copies.Element == MediaVersion {
        guard video != nil || audio != .bestAvailable || excludeDiscImages else { return .unknown }
        var hasShortfall = false
        for copy in copies where !copy.isExternalSource && copy.externalLink == nil {
            if excludeDiscImages && copy.isDiscImage {
                hasShortfall = true
                continue
            }
            let rich = copy.sourceMetadata
            let flattened = copy.flattenedSourceMetadata
            let picture = assessVideo(rich?.video ?? flattened.video)
            let sound = assessAudio(rich?.audio ?? flattened.audio)
            if picture == .meetsTarget && sound == .meetsTarget { return .meetsTarget }
            if picture == .belowTarget || sound == .belowTarget { hasShortfall = true }
        }
        return hasShortfall ? .belowTarget : .unknown
    }

    private func assessVideo(_ stream: MediaSourceMetadata.VideoStream?) -> Assessment {
        let minimum: Int
        switch video {
        case .uhd4K: minimum = 2000
        case .fullHD1080p: minimum = 1000
        case .hd720p: minimum = 700
        case nil, .bestAvailable: return .meetsTarget
        }
        // Same tiers as the technical badges, including cropped widescreen files.
        guard let lines = PlaybackDiagnostics.effectiveResolutionLines(width: stream?.width, height: stream?.height)
        else { return .unknown }
        return lines < minimum ? .belowTarget : .meetsTarget
    }

    private func assessAudio(_ stream: MediaSourceMetadata.AudioStream?) -> Assessment {
        guard audio != .bestAvailable else { return .meetsTarget }
        let codec = PlaybackDiagnostics.friendlyCodecName(stream?.codec)
        let tokens = [codec, stream?.profile].compactMap { $0 }.joined(separator: " ").lowercased()
            .split { !$0.isLetter && !$0.isNumber }
        let text = tokens.joined()
        let atmos = text.contains("atmos") || tokens.contains("joc")
        let trueHD = text.contains("truehd")
        let dtsX = text.contains("dtsx")
        let masterAudio = text.contains("dtshdma") || text.contains("dtshdmasteraudio")
            || text.contains("dcama") || text.contains("dtsma")
            || (codec == "DTS" && (tokens.contains("ma") || text.contains("masteraudio")))
        let dts = dtsX || masterAudio || text.contains("dtshd") || codec == "DTS"
        let dolbyDigitalPlus = codec == "Dolby Digital+"
        let otherKnownCodec = codec.map(Self.otherAudioCodecs.contains) == true
        switch audio {
        case .bestAvailable:
            return .meetsTarget
        case .dolbyAtmos:
            if atmos { return .meetsTarget }
            // TrueHD and E-AC-3 can carry Atmos. A codec without an object-audio
            // flag is not evidence that the objects are absent.
            return dts || otherKnownCodec ? .belowTarget : .unknown
        case .trueHD:
            if trueHD { return .meetsTarget }
            return dts || dolbyDigitalPlus || otherKnownCodec ? .belowTarget : .unknown
        case .dtsX:
            if dtsX { return .meetsTarget }
            return trueHD || atmos || dolbyDigitalPlus || otherKnownCodec ? .belowTarget : .unknown
        case .dtsHDMA:
            if masterAudio { return .meetsTarget }
            if dts && (tokens.contains("hra") || tokens.contains("core") || text.contains("highresolution")) {
                return .belowTarget
            }
            return trueHD || atmos || dolbyDigitalPlus || otherKnownCodec ? .belowTarget : .unknown
        }
    }

    private static let otherAudioCodecs: Set<String> = [
        "AAC", "Dolby Digital", "ALAC", "Opus", "FLAC", "Vorbis", "MP3", "MP2", "PCM",
    ]
}
