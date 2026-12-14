#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct BetterVersionSettingsSection: View {
    @Bindable private var model: PlaybackSettingsModel
    @Environment(\.locale) private var locale

    public init(model: PlaybackSettingsModel) {
        self.model = model
    }

    private var promptMode: BetterVersionPlaybackPromptMode {
        model.settings.betterVersions.promptMode
    }

    private var searchTimeoutOptions: [Int] {
        let current = model.settings.betterVersions.searchTimeoutSeconds
        let base = BetterVersionPreferences.searchTimeoutOptions
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    private var promptCountdownOptions: [Int] {
        let current = model.settings.betterVersions.promptCountdownSeconds
        let base = BetterVersionPreferences.promptCountdownOptions
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    private var maxOptionsPerSourceOptions: [Int] {
        let current = model.settings.betterVersions.maxOptionsPerSource
        let base = BetterVersionPreferences.maxOptionsPerSourceOptions
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    public var body: some View {
        SettingsSectionGroup("Better Version Checks") {
            SettingsMenuRow(
                title: "Mode",
                value: Text(promptMode.title)
            ) {
                Picker("Better Version Checks", selection: $model.settings.betterVersions.promptMode) {
                    ForEach(BetterVersionPlaybackPromptMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
            .accessibilityIdentifier("better-version-prompt-mode")

            if promptMode != .off {
                SettingsMenuRow(
                    title: "Search Wait Limit",
                    value: formattedSeconds(model.settings.betterVersions.searchTimeoutSeconds)
                ) {
                    Picker("Search Wait Limit", selection: $model.settings.betterVersions.searchTimeoutSeconds) {
                        ForEach(searchTimeoutOptions, id: \.self) { seconds in
                            formattedSeconds(seconds).tag(seconds)
                        }
                    }
                }
                .accessibilityIdentifier("better-version-search-timeout")

                if promptMode == .automatic {
                    SettingsMenuRow(
                        title: "Prompt Countdown",
                        value: formattedSeconds(model.settings.betterVersions.promptCountdownSeconds)
                    ) {
                        Picker("Prompt Countdown", selection: $model.settings.betterVersions.promptCountdownSeconds) {
                            ForEach(promptCountdownOptions, id: \.self) { seconds in
                                formattedSeconds(seconds).tag(seconds)
                            }
                        }
                    }
                    .accessibilityIdentifier("better-version-prompt-countdown")

                    SettingsMenuRow(
                        title: "Options Per Source",
                        value: formattedCount(model.settings.betterVersions.maxOptionsPerSource)
                    ) {
                        Picker("Options Per Source", selection: $model.settings.betterVersions.maxOptionsPerSource) {
                            ForEach(maxOptionsPerSourceOptions, id: \.self) { count in
                                formattedCount(count).tag(count)
                            }
                        }
                    }
                    .accessibilityIdentifier("better-version-options-per-source")
                }
            }
        } footer: {
            Text(promptMode.summary)
        }

        BetterVersionQualityTargetGroup(
            title: "Best Movie Quality",
            target: $model.settings.betterVersions.movieTarget,
            identifierPrefix: "better-version-movie"
        )

        BetterVersionQualityTargetGroup(
            title: "Best TV Quality",
            target: $model.settings.betterVersions.tvTarget,
            identifierPrefix: "better-version-tv"
        )
    }

    private func formattedSeconds(_ seconds: Int) -> Text {
        Text(
            verbatim: Duration.seconds(seconds).formatted(
                .units(allowed: [.seconds], width: .abbreviated)
                    .locale(locale)
            )
        )
    }

    private func formattedCount(_ count: Int) -> Text {
        Text(verbatim: count.formatted(.number.locale(locale)))
    }
}

private struct BetterVersionQualityTargetGroup: View {
    let title: LocalizedStringResource
    @Binding var target: BetterVersionQualityTarget
    let identifierPrefix: String

    var body: some View {
        SettingsSectionGroup(title) {
            SettingsMenuRow(title: "Resolution", value: Text(target.video.title)) {
                Picker("Resolution", selection: $target.video) {
                    ForEach(MediaRequestVideo.allCases) { video in
                        Text(video.title).tag(video)
                    }
                }
            }
            .accessibilityIdentifier("\(identifierPrefix)-resolution")

            SettingsMenuRow(title: "Audio", value: target.audio.displayTitle) {
                Picker("Audio", selection: $target.audio) {
                    ForEach(MediaRequestAudio.allCases) { audio in
                        audio.displayTitle.tag(audio)
                    }
                }
            }
            .accessibilityIdentifier("\(identifierPrefix)-audio")

            Toggle("Prefer HDR", isOn: $target.preferHDR)
                .accessibilityIdentifier("\(identifierPrefix)-prefer-hdr")

            Toggle("Avoid ISO disc images", isOn: $target.excludeDiscImages)
                .accessibilityIdentifier("\(identifierPrefix)-avoid-iso")
        }
    }
}
#endif
