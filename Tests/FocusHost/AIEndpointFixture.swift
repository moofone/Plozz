import CoreModels
import CoreNetworking
import CoreSecureStore
import CoreUI
import FeatureSettings
import SwiftUI

/// Settings > AI Service with nothing saved to the Keychain. The form starts filled in from
/// `PLOZZ_FIXTURE_AI_ADDRESS` and `PLOZZ_FIXTURE_AI_MODEL`, and Test sends a real request.
struct AIEndpointFixture: View {
    @State private var model: AIEndpointModel

    init() {
        let environment = ProcessInfo.processInfo.environment
        let model = AIEndpointModel(
            store: AIEndpointStore(secureStore: InMemorySecureStore()),
            check: { await OpenAIChatClient().check($0) }
        )
        model.address = environment["PLOZZ_FIXTURE_AI_ADDRESS"] ?? "http://127.0.0.1:8797/v1"
        model.model = environment["PLOZZ_FIXTURE_AI_MODEL"] ?? "ok"
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            AIEndpointSettingsView(model: model)
        }
        .background { AppBackground(palette: .pureBlack).ignoresSafeArea() }
        .environment(\.themePalette, .pureBlack)
        .preferredColorScheme(.dark)
        .environment(\.locale, Locale(identifier: "en_US"))
    }
}
