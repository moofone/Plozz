#if os(tvOS)
import CoreUI
import SonosControl
import SwiftUI

/// Opt-in for showing a Sonos speaker's real volume and input format.
/// Off by default; device-local; reads the speaker only.
struct SonosVolumeSettingsControl: View {
    @Bindable var service: SonosVolumeService
    @State private var discovered: [SonosDiscoveredSpeaker] = []
    @State private var isSearching = false

    var body: some View {
        SettingsControlRows {
            SettingsDescribedControl {
                Toggle("Show Sonos volume", isOn: enabledBinding)
            } description: {
                Text("When you change volume with your remote, shows the Sonos speaker’s actual level and the audio format it’s receiving. Plozz reads the speaker over your local network and never changes its volume.")
            }
            .settingsSearchAnchor("sonos-volume")

            if service.settings.isEnabled {
                SettingsMenuRow(title: "Speaker", value: speakerName) {
                    Picker("Speaker", selection: speakerBinding) {
                        if let current = service.settings.speaker,
                           !discovered.contains(where: { $0.speaker.uuid == current.uuid }) {
                            Text(verbatim: label(room: current.roomName, model: current.model))
                                .tag(Optional(current.uuid))
                        }
                        ForEach(discovered.filter { !$0.isSubwoofer }) { item in
                            Text(verbatim: label(room: item.speaker.roomName, model: item.displayName))
                                .tag(Optional(item.speaker.uuid))
                        }
                    }
                }

                if !discovered.isEmpty {
                    SonosSystemGallery(speakers: discovered, selectedUUID: service.settings.speaker?.uuid) { picked in
                        var settings = service.settings
                        settings.speaker = picked.speaker
                        service.update(settings)
                        Task { await service.refreshNow() }
                    }
                }

                Button {
                    Task { await search() }
                } label: {
                    Text(isSearching ? "Searching for speakers…" : "Search again")
                }
                .disabled(isSearching)

                SettingsMenuRow(title: "Audio format", value: formatDisplayName(service.settings.formatDisplay)) {
                    Picker("Audio format", selection: formatDisplayBinding) {
                        ForEach(SonosVolumeSettings.FormatDisplay.allCases, id: \.self) { option in
                            formatDisplayName(option).tag(option)
                        }
                    }
                }

                SettingsDescribedControl {
                    statusText
                } description: {
                    Text("Status")
                }
            }
        }
        .task(id: service.settings.isEnabled) {
            guard service.settings.isEnabled else { return }
            await search()
            await service.refreshNow()
        }
    }

    // MARK: Bindings

    private var enabledBinding: Binding<Bool> {
        Binding(get: { service.settings.isEnabled }, set: { enabled in
            var settings = service.settings
            settings.isEnabled = enabled
            service.update(settings)
        })
    }

    private var speakerBinding: Binding<String?> {
        Binding(get: { service.settings.speaker?.uuid }, set: { uuid in
            guard let picked = discovered.first(where: { $0.speaker.uuid == uuid }) else { return }
            var settings = service.settings
            settings.speaker = picked.speaker
            service.update(settings)
            Task { await service.refreshNow() }
        })
    }

    private var formatDisplayBinding: Binding<SonosVolumeSettings.FormatDisplay> {
        Binding(get: { service.settings.formatDisplay }, set: { option in
            var settings = service.settings
            settings.formatDisplay = option
            service.update(settings)
        })
    }

    // MARK: Copy

    private var speakerName: Text {
        guard let speaker = service.settings.speaker else {
            return isSearching ? Text("Searching…") : Text("None")
        }
        return Text(verbatim: label(room: speaker.roomName, model: speaker.model.replacingOccurrences(of: "Sonos ", with: "")))
    }

    private func label(room: String, model: String) -> String {
        room.isEmpty ? model : "\(room) · \(model)" // l10n:content - speaker names come from the Sonos system
    }

    private func formatDisplayName(_ option: SonosVolumeSettings.FormatDisplay) -> Text {
        switch option {
        case .whenChanged: Text("Show when it changes")
        case .always: Text("Always show")
        }
    }

    @ViewBuilder private var statusText: some View {
        let state = service.controller.state
        if service.settings.speaker == nil {
            Text(discovered.isEmpty && !isSearching ? "No Sonos speakers found on this network." : "Choose a speaker.")
        } else if let error = state.lastError {
            Text("Can’t reach the speaker (\(String(describing: error))). The last known volume is shown as out of date.")
        } else if let volume = state.volume {
            let format = state.inputFormat?.label ?? "—"
            if state.isMuted == true {
                Text("Muted · Volume \(volume) · \(format)")
            } else {
                Text("Volume \(volume) · \(format)")
            }
        } else {
            Text("Connecting…")
        }
    }

    private func search() async {
        isSearching = true
        defer { isSearching = false }
        discovered = await SonosDiscovery().discover(includeSubwoofers: true)
        // Suggest the home-theater product on first use.
        if service.settings.speaker == nil, let first = discovered.first(where: { $0.isHomeTheater && !$0.isSubwoofer }) {
            var settings = service.settings
            settings.speaker = first.speaker
            service.update(settings)
            await service.refreshNow()
        }
    }
}

/// Every Sonos device found on the network, drawn by model and grouped by room.
/// Speakers with their own volume can be chosen; subwoofers are shown as part
/// of their room's system.
struct SonosSystemGallery: View {
    let speakers: [SonosDiscoveredSpeaker]
    let selectedUUID: String?
    let onSelect: (SonosDiscoveredSpeaker) -> Void

    private var ordered: [SonosDiscoveredSpeaker] {
        speakers.sorted {
            if $0.speaker.roomName != $1.speaker.roomName { return $0.speaker.roomName < $1.speaker.roomName }
            return rank($0) < rank($1)
        }
    }

    private func rank(_ item: SonosDiscoveredSpeaker) -> Int {
        item.isHomeTheater ? 0 : item.isSubwoofer ? 2 : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your Sonos system").font(.headline)
            ScrollView(.horizontal) {
                HStack(spacing: 32) {
                    ForEach(ordered) { item in
                        if item.isSubwoofer {
                            card(item).opacity(0.85)
                        } else {
                            Button { onSelect(item) } label: { card(item) }
                                .buttonStyle(.card)
                        }
                    }
                }
                .padding(.vertical, 24)
                .padding(.horizontal, 8)
            }
            .scrollClipDisabled()
        }
    }

    private func card(_ item: SonosDiscoveredSpeaker) -> some View {
        VStack(spacing: 12) {
            Image(item.artwork.rawValue)
                .resizable()
                .scaledToFit()
                .frame(width: 200, height: 110)
                .accessibilityHidden(true)
            Text(verbatim: item.speaker.roomName) // l10n:content - room name from the Sonos system
                .font(.callout.weight(.semibold))
            HStack(spacing: 6) {
                Text(verbatim: item.displayName) // l10n:content - product name from the speaker
                if item.speaker.uuid == selectedUUID {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(width: 240)
        .padding(20)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(item.speaker.uuid == selectedUUID ? .isSelected : [])
    }
}
#endif

