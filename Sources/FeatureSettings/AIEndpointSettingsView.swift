#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

/// Points Plozz at a server that speaks the OpenAI API. Shared by the household.
public struct AIEndpointSettingsView: View {
    @Bindable private var model: AIEndpointModel
    @State private var test = 0

    public init(model: AIEndpointModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                SettingsPageHeader("AI Service")
                SettingsPanel(title: "OpenAI-Compatible Server", contentPadding: .settingsPanelRowContent) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Use OpenAI, or any server that works the same way. What you ask is sent to this address, along with the current search filters. Your library and watch history are not.")
                            .font(.callout)
                            .plozzForeground(.secondary)
                        fields
                        status
                        actions
                    }
                }
            }
            .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 24)
        }
        .scrollClipDisabled()
        .task(id: test) { if test > 0 { await model.test() } }
    }

    @ViewBuilder private var fields: some View {
        SettingsInputRow("Address", status: addressStatus) {
            TextField(text: $model.address) { Text(verbatim: AIEndpoint.openAIAddress) }
                .textContentType(.URL)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
        }
        .settingsWorkspaceEntry()
        .settingsSearchAnchor("ai-address")
        SettingsInputRow("API Key", status: Text(model.keepsSavedKey ? "API key. One is saved; leave this blank to keep it." : "API key. Leave blank if the server doesn’t need one.")) {
            SecureField("API Key", text: $model.key)
                .textContentType(.password)
                .autocorrectionDisabled()
        }
        .settingsSearchAnchor("ai-key")
        SettingsInputRow("Model", status: Text("Model name, as the service spells it.")) {
            TextField("Model", text: $model.model)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
        }
        .settingsSearchAnchor("ai-model")
    }

    /// Shows what a shortened address became before anything is sent there.
    private var addressStatus: Text {
        guard let url = AIEndpoint.baseURL(from: model.address) else { return Text("Enter a web address.").foregroundStyle(.red) }
        return url.absoluteString == model.address ? Text("Server address.") : Text("Server address: \(url.absoluteString)")
    }

    @ViewBuilder private var status: some View {
        switch model.status {
        case .idle: EmptyView()
        case .checking: Label("Checking…", systemImage: "hourglass").font(.callout).plozzForeground(.secondary)
        case .storageFailed: result("Couldn’t change the saved settings. Try again.", "exclamationmark.triangle.fill", .red)
        case let .checked(check):
            switch check {
            case .working: result("It works.", "checkmark.circle.fill", .green)
            case .keyRejected: result("The server rejected the key.", "xmark.octagon.fill", .red)
            case .unknownModel: result("The server doesn’t have that model.", "xmark.octagon.fill", .red)
            case .notCompatible: result("Something answered, but not like the OpenAI API. Check the address.", "xmark.octagon.fill", .red)
            case .limitReached: result("The service is out of credit or asked for a pause.", "clock.badge.exclamationmark", .orange)
            case .unreachable: result("Couldn’t reach the server.", "wifi.exclamationmark", .orange)
            }
        }
    }

    private func result(_ text: LocalizedStringKey, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.callout.weight(.medium))
            .foregroundStyle(color)
            .accessibilityIdentifier("ai-endpoint-status")
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button { model.save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                .plozzActionButton()
                .disabled(!model.canSave)
            Button { test += 1 } label: { Label("Test", systemImage: "checkmark.shield") }
                .plozzActionButton(role: .secondary)
                .disabled(model.draft == nil || model.status == .checking)
            if model.saved != nil {
                Button(role: .destructive) { model.remove() } label: { Label("Remove", systemImage: "trash") }
                    .plozzActionButton(role: .secondary)
            }
        }
    }
}
#endif
