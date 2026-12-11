#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

/// Where Sonos settings is reached from: Start before a room is chosen, the sound profiles page after.
///
/// Link it as a row on the Settings page that lists the audio and integration settings.
public struct SonosSettingsEntry: View {
    @State private var model: SonosSettingsModel
    @State private var showsProfiles: Bool
    @SettingsPageDismiss private var dismiss

    /// `namespace` is the Plozz profile's id (`nil` for the primary profile), as for the other settings stores.
    public init(
        namespace: String? = nil,
        discovery: any SonosDiscovering = SonosClient(),
        control: any SonosControlling = SonosClient(),
        store: (any SonosSoundProfilesStoring)? = nil,
        defaults: UserDefaults = .standard
    ) {
        let model = SonosSettingsModel(
            discovery: discovery, control: control,
            store: store ?? SonosSoundProfilesStore(defaults: defaults, namespace: namespace),
            disabledStore: SonosDisabledProfiles(defaults: defaults, namespace: namespace))
        _model = State(initialValue: model)
        _showsProfiles = State(initialValue: model.hasRoom)
    }

    public var body: some View {
        if showsProfiles {
            SonosProfilesPage(model: model)
        } else {
            SonosStartFlowView(model: model, onProfiles: { showsProfiles = true }, onDone: { dismiss() })
        }
    }
}
#endif
