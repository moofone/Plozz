#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

/// The "Artwork Sources" panel on the Metadata Providers page: the same reorder-and-disable list as the providers
/// above it, deciding whether TMDB's artwork or the provider's own is shown for IPTV titles. Shared by all profiles,
/// like the rest of that page.
struct ArtworkSourcesSettingsView: View {
    @State private var model: ArtworkSourceSettingsModel
    @Binding private var isReordering: Bool

    init(model: ArtworkSourceSettingsModel? = nil, isReordering: Binding<Bool>) {
        _model = State(initialValue: model ?? ArtworkSourceSettingsModel())
        _isReordering = isReordering
    }

    var body: some View {
        SettingsPanel(title: "Artwork Sources", contentPadding: .settingsPanelRowContent) {
            VStack(alignment: .leading, spacing: 16) {
                Text(Self.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LiftableReorderList(
                    sections: model.settings.sections,
                    disabledSectionTitle: Self.disabledSectionTitle,
                    disabledPlaceholder: Self.disabledPlaceholder,
                    isLifting: $isReordering,
                    visibilityActions: .enableDisable,
                    row: { LiftableReorderList.Row(title: Text(Self.title(for: $0)), detail: Text(Self.detail(for: $0))) },
                    onChange: { model.settings.setSections($0) }
                )
                .accessibilityIdentifier("artwork-sources-list")

                #if os(tvOS)
                if model.settings.sections != ArtworkSourceSettings.default.sections {
                    Button(role: .destructive) {
                        model.resetToDefaults()
                    } label: {
                        Label(Self.resetTitle, systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SettingsFormButtonStyle())
                    .disabled(isReordering)
                    .padding(.top, 6)
                }
                #endif
            }
        }
    }

    static func title(for source: ArtworkSource) -> LocalizedStringResource {
        switch source {
        case .tmdb:
            LocalizedStringResource(
                "artworkSources.tmdb", defaultValue: "TMDB",
                comment: "Artwork source row: The Movie Database's posters and backgrounds. Brand name."
            )
        case .metadataProviders:
            LocalizedStringResource(
                "artworkSources.metadataProviders", defaultValue: "Other Metadata Providers",
                comment: "Artwork source row: every metadata provider except TMDB (TheTVDB, TVmaze, Wikidata, …)."
            )
        case .provider:
            LocalizedStringResource(
                "artworkSources.provider", defaultValue: "Provider",
                comment: "Artwork source row: the posters the IPTV provider lists itself."
            )
        }
    }

    static func detail(for source: ArtworkSource) -> LocalizedStringResource {
        switch source {
        case .tmdb:
            LocalizedStringResource(
                "artworkSources.tmdb.detail", defaultValue: "Matched by the title's TMDB ID",
                comment: "Secondary line of the TMDB artwork source row."
            )
        case .metadataProviders:
            LocalizedStringResource(
                "artworkSources.metadataProviders.detail", defaultValue: "In the order listed above",
                comment: "Secondary line of the other-metadata-providers artwork source row; refers to the Metadata Providers list on the same page."
            )
        case .provider:
            LocalizedStringResource(
                "artworkSources.provider.detail", defaultValue: "The provider's own posters and channel icons",
                comment: "Secondary line of the provider artwork source row."
            )
        }
    }

    private static let explanation = LocalizedStringResource(
        "artworkSources.explanation",
        defaultValue: "For IPTV movies and shows. Each source is tried from the top until one has artwork; a disabled source is never used.",
        comment: "Explains the Artwork Sources list on the Metadata Providers settings page."
    )

    private static let disabledSectionTitle = LocalizedStringResource(
        "artworkSources.disabledDivider", defaultValue: "Disabled",
        comment: "Divider in the artwork-sources list; sources below it are not used."
    )

    #if os(tvOS)
    private static let disabledPlaceholder = LocalizedStringResource(
        "artworkSources.disabledPlaceholder.tv", defaultValue: "Move a source here to stop using it.",
        comment: "Empty-state drop target under the Disabled divider of the artwork-sources list on Apple TV."
    )
    #else
    private static let disabledPlaceholder = LocalizedStringResource(
        "artworkSources.disabledPlaceholder", defaultValue: "Drag a source here to turn it off",
        comment: "Empty-state drop target under the Disabled divider of the artwork-sources list on iPhone/iPad."
    )
    #endif

    private static let resetTitle = LocalizedStringResource(
        "artworkSources.reset", defaultValue: "Reset to TMDB First",
        comment: "Button that restores the default artwork-source order (TMDB, the other metadata providers, then the provider)."
    )
}
#endif
