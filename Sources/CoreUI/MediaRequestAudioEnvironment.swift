import CoreModels
import SwiftUI

/// The Seerr quality choice (resolution, and audio for movies) for requests,
/// provided by the app shell so detail pages need no Seerr dependency. `nil`
/// (the default) hides the choice.
public struct MediaRequestAudioActions {
    /// The choice for one title; `nil` hides it (no Seerr, or the account
    /// can't choose a quality profile).
    public var state: @MainActor (MediaItem) async -> MediaRequestAudioState?
    /// Picks the audio for this title's next request only.
    public var select: @MainActor (MediaRequestAudio, MediaItem) -> Void
    /// Moves the title's open request to Best Available in place.
    public var switchToBestAvailable: @MainActor (MediaItem) async -> MediaRequestActionResult
    /// Picks the resolution for this title's next request only.
    public var selectVideo: @MainActor (MediaRequestVideo, MediaItem) -> Void

    public init(
        state: @escaping @MainActor (MediaItem) async -> MediaRequestAudioState?,
        select: @escaping @MainActor (MediaRequestAudio, MediaItem) -> Void,
        switchToBestAvailable: @escaping @MainActor (MediaItem) async -> MediaRequestActionResult,
        selectVideo: @escaping @MainActor (MediaRequestVideo, MediaItem) -> Void = { _, _ in }
    ) {
        self.state = state
        self.select = select
        self.switchToBestAvailable = switchToBestAvailable
        self.selectVideo = selectVideo
    }
}

public extension MediaRequestAudio {
    /// Menu and settings label; codec brands never enter the catalog.
    var displayTitle: Text {
        if let formatName { return Text(verbatim: formatName) }
        return Text("Best Available")
    }

    /// Short form for the action pill or open request status.
    var shortDisplayTitle: Text? {
        shortFormatName.map { Text(verbatim: $0) }
    }
}

public extension MediaRequestVideo {
    /// The menu label names the default resolution in parentheses when known.
    func displayTitle(defaultVideo: MediaRequestVideo?) -> Text {
        let title = Text(self.title)
        guard self == .bestAvailable, let defaultVideo else { return title }
        return title + Text(verbatim: " (") + Text(defaultVideo.shortTitle ?? defaultVideo.title) + Text(verbatim: ")")
    }
}

public extension MediaRequestAudioState {
    /// The open request's resolution and audio format, e.g. “4K · Atmos”.
    var requestedQualityText: Text? {
        let video = requestedVideo?.shortTitle.map { Text($0) }
        let audio = requested?.shortDisplayTitle
        if let video, let audio { return video + Text(verbatim: " · ") + audio }
        return video ?? audio
    }
}

public extension EnvironmentValues {
    @Entry var mediaRequestAudio: MediaRequestAudioActions? = nil
}
