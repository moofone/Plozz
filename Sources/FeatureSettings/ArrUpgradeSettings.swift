#if canImport(SwiftUI)
import CoreUI
import SeerService
import SwiftUI
import UIKit

struct ArrUpgradeSettings: View {
    let seer: SeerService
    let profileID: String
    @State private var editing: ArrManager?

    var body: some View {
        SettingsSectionGroup("Upgrade Searches") {
            ForEach(ArrManager.allCases) { manager in
                Button { editing = manager } label: {
                    managerSummary(manager)
                }
                .settingsActionRow()
            }
        }
        .sheet(item: $editing) { manager in
            ArrUpgradeEditor(seer: seer, profileID: profileID, manager: manager)
        }
    }

    private func managerSummary(_ manager: ArrManager) -> some View {
        HStack {
            Text(verbatim: manager.name)
            Spacer()
            if let address = seer.upgradeAddress(for: manager) {
                Text(verbatim: address).lineLimit(1).plozzForeground(.secondary)
            } else {
                Text("Not set up").plozzForeground(.secondary)
            }
        }
    }
}

private struct ArrUpgradeEditor: View {
    let seer: SeerService
    let profileID: String
    let manager: ArrManager
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var key = ""
    @State private var error: LocalizedStringResource?

    var body: some View {
        SeerAccountPage(title: Text(verbatim: manager.name)) {
            SettingsSectionGroup {
                SettingsInputRow("Server address") {
                    TextField("Server address", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .settingsWorkspaceEntry()
                }
                SettingsInputRow("API key") {
                    SecureField("API key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .settingsSignInFields()
            Text("The API key gives this profile direct access to the media manager. Searches use the item’s current quality profile and may download a replacement. Use HTTPS to protect the key in transit.")
                .font(.footnote).plozzForeground(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            SettingsSectionGroup {
                Button("Save") {
                    apply { try seer.saveUpgradeConnection(manager, address: address, apiKey: key, expectedProfileID: profileID) }
                }
                .settingsActionRow()
                .disabled(address.isEmpty || key.isEmpty)
                if seer.upgradeAddress(for: manager) != nil {
                    Button("Remove Connection", role: .destructive) {
                        apply { try seer.removeUpgradeConnection(manager, expectedProfileID: profileID) }
                    }
                    .settingsActionRow()
                }
            }
        }
        .onAppear { address = seer.upgradeAddress(for: manager) ?? "" }
        .onChange(of: seer.upgradeSettingsProfileID) { if seer.upgradeSettingsProfileID != profileID { dismiss() } }
    }

    private func apply(_ action: () throws -> Void) {
        do {
            try action()
            key = ""
            dismiss()
        } catch let failure as ArrUpgradeFailure {
            error = failure.message
        } catch {
            self.error = ArrUpgradeFailure.storageFailed.message
        }
    }
}
#endif
