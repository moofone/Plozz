#if os(tvOS)
import CoreUI
import SonosControl
import SwiftUI

/// Content categories Plozz can currently detect. Live TV and music use other
/// playback paths and are not offered until those report playback.
extension SonosContentCategory {
    static let offered: [SonosContentCategory] = [.movies, .tvShows, .otherVideo]
}

enum SonosProfileTarget: Hashable {
    case content(SonosContentCategory)
    case night
}

// MARK: Settings rows

enum SonosSoundProfileRows {
    @MainActor
    static func rows(service: SonosVolumeService) -> [SettingsSplitRow] {
        var rows: [SettingsSplitRow] = [
            SettingsSplitRow(id: "sonos-profiles-overview", title: "Sound profiles") {
                SonosSoundProfilesOverview(service: service)
            }
        ]
        for category in SonosContentCategory.offered {
            rows.append(
                SettingsSplitRow(id: "sonos-profile-\(category.rawValue)", title: category.title) {
                    SonosProfileEditor(service: service, target: .content(category))
                }.page(summary: SonosProfileSummary.text(service.settings.activeProfiles.profile(category)))
            )
        }
        rows.append(
            SettingsSplitRow(id: "sonos-profile-night", title: "Night") {
                SonosProfileEditor(service: service, target: .night)
            }.page(summary: SonosProfileSummary.text(service.settings.activeProfiles.night.profile))
        )
        return rows
    }
}

extension SonosContentCategory {
    var title: LocalizedStringResource {
        switch self {
        case .movies: "Movies"
        case .tvShows: "TV shows"
        case .liveTV: "Live TV"
        case .music: "Music"
        case .otherVideo: "Other video"
        }
    }
}

// MARK: Overview

struct SonosSoundProfilesOverview: View {
    @Bindable var service: SonosVolumeService

    var body: some View {
        SettingsControlRows {
            if let speaker = service.settings.speaker {
                SonosSpeakerHeader(speaker: speaker)
            }
            SettingsDescribedControl {
                Toggle("Change speaker settings during playback", isOn: enabledBinding)
                    .disabled(service.settings.activeSpeaker == nil)
            } description: {
                Text("When playback starts, Plozz switches this speaker to the profile for what you’re watching, and puts every setting back when playback stops or Apple TV sleeps. A setting you change yourself during playback is left as you set it.")
            }
            .settingsSearchAnchor("sonos-sound-profiles")

            if let pending = service.pendingRestore {
                SettingsDescribedControl {
                    Button("Restore speaker now") { service.restoreSpeakerNow() }
                } description: {
                    Text("\(pending.controls.count + (pending.volume == nil ? 0 : 1)) settings are waiting to be put back on \(pending.speaker.roomName).")
                }
            }
        }
        .task(id: service.settings.speaker?.uuid) {
            if service.settings.activeProfiles.supportedControls == nil { await service.probeSpeaker() }
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { service.settings.activeProfiles.isEnabled }, set: { enabled in
            var settings = service.settings
            settings.activeProfiles.isEnabled = enabled
            service.update(settings)
        })
    }
}

/// The chosen speaker, drawn with its model's illustration.
struct SonosSpeakerHeader: View {
    let speaker: SonosSpeaker

    var body: some View {
        HStack(spacing: 32) {
            Image(SonosSpeakerArtwork(model: speaker.model).rawValue)
                .resizable()
                .scaledToFit()
                .frame(width: 220, height: 90)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: speaker.roomName) // l10n:content - room name from the Sonos system
                    .font(.headline)
                Text(verbatim: speaker.model.replacingOccurrences(of: "Sonos ", with: "")) // l10n:content - product name
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Editor

struct SonosProfileEditor: View {
    @Bindable var service: SonosVolumeService
    let target: SonosProfileTarget
    @State private var current: [SonosSoundControl: Int] = [:]
    @State private var currentVolume: Int?

    var body: some View {
        SettingsControlRows {
            Toggle("Use this profile", isOn: profileBinding.isEnabled)

            if case .night = target {
                SettingsMenuRow(title: "From", value: Text(verbatim: Self.time(nightBinding.wrappedValue.startMinute))) {
                    Picker("From", selection: nightBinding.startMinute) { timeOptions }
                }
                SettingsMenuRow(title: "Until", value: Text(verbatim: Self.time(nightBinding.wrappedValue.endMinute))) {
                    Picker("Until", selection: nightBinding.endMinute) { timeOptions }
                }
                Text("Night settings are layered on top of the content profile during these hours.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            SettingsDescribedControl {
                Button("Use current speaker settings") { copyCurrent() }
                    .disabled(current.isEmpty)
            } description: {
                Text("Fills every setting with the speaker’s current value. Set the ones you don’t care about back to Don’t change.")
            }

            sectionTitle("Volume")
            volumeRow(title: "Start volume", keyPath: \.startVolume)
            volumeRow(title: "Volume limit", keyPath: \.volumeLimit)

            ForEach(Self.sections, id: \.title.key) { section in
                let controls = section.controls.filter(isAvailable)
                if !controls.isEmpty {
                    sectionTitle(section.title)
                    ForEach(controls, id: \.self) { control in controlRow(control) }
                    if controls.contains(.dialogSync) {
                        Text("Adds to the player’s Audio Delay and to your TV’s own lip-sync setting. Set the delay in one place.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if controls.contains(where: { $0 == .speechEnhancement || $0 == .speechEnhancementBasic }) {
                        Text("The player’s Dialogue Enhancement lifts dialogue too. Plozz warns you when both are on.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: service.settings.speaker?.uuid) {
            current = await service.probeSpeaker()
            currentVolume = service.controller.state.volume
        }
    }

    // MARK: Rows

    private func sectionTitle(_ title: LocalizedStringResource) -> some View {
        Text(title).font(.headline).padding(.top, 12)
    }

    private func controlRow(_ control: SonosSoundControl) -> some View {
        let binding = controlBinding(control)
        return SettingsMenuRow(title: control.title, value: valueText(binding.wrappedValue, control: control)) {
            Picker(control.title, selection: binding) {
                Text("Don’t change").tag(Int?.none)
                ForEach(Array(control.choices), id: \.self) { value in
                    optionLabel(SonosControlValue.label(value, for: control), isCurrent: current[control] == value)
                        .tag(Optional(value))
                }
            }
        }
    }

    private func volumeRow(title: LocalizedStringResource, keyPath: WritableKeyPath<SonosSoundProfile, Int?>) -> some View {
        let binding = Binding<Int?>(
            get: { profileBinding.wrappedValue[keyPath: keyPath] },
            set: { profileBinding.wrappedValue[keyPath: keyPath] = $0 }
        )
        let maximum = service.settings.maximumVolume
        return SettingsMenuRow(title: title, value: binding.wrappedValue.map { Text(verbatim: "\($0)") } ?? Text("Don’t change")) {
            Picker(title, selection: binding) {
                Text("Don’t change").tag(Int?.none)
                ForEach(Array(stride(from: 0, through: maximum, by: 1)), id: \.self) { value in
                    optionLabel(Text(verbatim: "\(value)"), isCurrent: currentVolume == value).tag(Optional(value))
                }
            }
        }
    }

    private func optionLabel(_ label: Text, isCurrent: Bool) -> Text {
        isCurrent ? Text("\(label) · current") : label
    }

    private func valueText(_ value: Int?, control: SonosSoundControl) -> Text {
        value.map { SonosControlValue.label($0, for: control) } ?? Text("Don’t change")
    }

    private var timeOptions: some View {
        ForEach(Array(stride(from: 0, to: 1440, by: 30)), id: \.self) { minute in
            Text(verbatim: Self.time(minute)).tag(minute)
        }
    }

    static func time(_ minute: Int) -> String {
        let date = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    // MARK: Model

    private func isAvailable(_ control: SonosSoundControl) -> Bool {
        guard let speaker = service.settings.speaker, control.applies(toModel: speaker.model) else { return false }
        return service.settings.activeProfiles.supportedControls?.contains(control) ?? true
    }

    private var profileBinding: Binding<SonosSoundProfile> {
        Binding(get: {
            switch target {
            case let .content(category): service.settings.activeProfiles.profile(category)
            case .night: service.settings.activeProfiles.night.profile
            }
        }, set: { profile in
            var settings = service.settings
            switch target {
            case let .content(category): settings.activeProfiles.profiles[category] = profile
            case .night: settings.activeProfiles.night.profile = profile
            }
            service.update(settings)
        })
    }

    private var nightBinding: Binding<SonosNightProfile> {
        Binding(get: { service.settings.activeProfiles.night }, set: { night in
            var settings = service.settings
            settings.activeProfiles.night = night
            service.update(settings)
        })
    }

    private func controlBinding(_ control: SonosSoundControl) -> Binding<Int?> {
        Binding(get: { profileBinding.wrappedValue.controls[control] }, set: { value in
            var profile = profileBinding.wrappedValue
            if let value, control.range.contains(value) { profile.controls[control] = value } else { profile.controls[control] = nil }
            profileBinding.wrappedValue = profile
        })
    }

    private func copyCurrent() {
        var profile = profileBinding.wrappedValue
        for (control, value) in current where isAvailable(control) && control.choices.contains(value) {
            profile.controls[control] = value
        }
        profileBinding.wrappedValue = profile
    }

    struct Section {
        let title: LocalizedStringResource
        let controls: [SonosSoundControl]
    }

    static let sections: [Section] = [
        Section(title: "Dialogue", controls: [.speechEnhancement, .speechEnhancementLevel, .speechEnhancementBasic, .nightSound]),
        Section(title: "EQ", controls: [.bass, .treble, .loudness]),
        Section(title: "Surround", controls: [.surrounds, .surroundLevelTV, .surroundLevelMusic, .musicSurroundMode]),
        Section(title: "Height", controls: [.heightLevel]),
        Section(title: "Sub", controls: [.sub, .subLevel]),
        Section(title: "Sync", controls: [.dialogSync]),
    ]
}

// MARK: Copy

extension SonosSoundControl {
    var title: LocalizedStringResource {
        switch self {
        case .speechEnhancement, .speechEnhancementBasic: "Speech enhancement"
        case .speechEnhancementLevel: "Speech enhancement level"
        case .nightSound: "Night sound"
        case .bass: "Bass"
        case .treble: "Treble"
        case .loudness: "Loudness"
        case .surrounds: "Surrounds"
        case .surroundLevelTV: "TV surround level"
        case .surroundLevelMusic: "Music surround level"
        case .musicSurroundMode: "Music surround playback"
        case .heightLevel: "Height level"
        case .sub: "Sub"
        case .subLevel: "Sub level"
        case .dialogSync: "TV Dialog Sync"
        }
    }
}

enum SonosControlValue {
    static func label(_ value: Int, for control: SonosSoundControl) -> Text {
        switch control {
        case .speechEnhancementLevel:
            switch value {
            case 1: Text("Low")
            case 2: Text("Medium")
            case 3: Text("High")
            case 4: Text("Max")
            default: Text("Off")
            }
        case .musicSurroundMode:
            value == 0 ? Text("Ambient") : Text("Full")
        case .dialogSync:
            value == 0 ? Text("Off") : Text(verbatim: "\(value)")
        case _ where control.isSwitch:
            value == 1 ? Text("On") : Text("Off")
        default:
            Text(verbatim: value > 0 ? "+\(value)" : value < 0 ? "−\(-value)" : "0")
        }
    }
}

enum SonosProfileSummary {
    /// "Speech enhancement Medium · Night sound On · Volume 25", or "Off".
    static func text(_ profile: SonosSoundProfile) -> Text {
        guard profile.isEnabled, !profile.isEmpty else { return Text("Off") }
        var parts: [Text] = profile.controls.sorted { $0.key < $1.key }.prefix(3).map { control, value in
            Text("\(Text(control.title)) \(SonosControlValue.label(value, for: control))")
        }
        if let volume = profile.startVolume { parts.append(Text("Volume \(volume)")) }
        if let limit = profile.volumeLimit { parts.append(Text("Limit \(limit)")) }
        let extra = profile.controls.count - 3
        if extra > 0 { parts.append(Text("+\(extra) more")) }
        return parts.dropFirst().reduce(parts.first ?? Text("Off")) { Text("\($0) · \($1)") }
    }
}
#endif
