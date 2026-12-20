#if os(tvOS)
import CoreModels
import FeatureHomeCore
import SwiftUI

/// "Request a better version": compares an IPTV stream's real quality with the household
/// target and offers a Seerr request. The model owns the lookups; this view only renders.
struct IPTVBetterVersionSheet: View {
    let model: IPTVBetterVersionModel
    let onRequest: () -> Void
    let onClose: () -> Void

    private enum Field: Hashable { case request, close }

    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Request a better version")
                    .font(.title2.bold())
                Text(verbatim: model.item.title)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 16) {
                streamRow
                Text(targetText)
                    .accessibilityIdentifier("iptv-better-version-target")
                verdictRow
                seerrRow
            }
            .font(.body)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.stream)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.seerr)

            HStack(spacing: 24) {
                if model.showsRequest {
                    Button("Request", action: onRequest)
                        .disabled(!model.canRequest)
                        .focused($focus, equals: .request)
                        .accessibilityIdentifier("iptv-better-version-request")
                        .accessibilityHint(Text("Asks Seerr to get a better copy of this title"))
                }
                Button("Close", action: onClose)
                    .focused($focus, equals: .close)
                    .accessibilityIdentifier("iptv-better-version-close")
            }
        }
        .padding(60)
        .frame(maxWidth: 1100, alignment: .leading)
        .defaultFocus($focus, defaultField)
        .onAppear {
            model.start()
            focus = defaultField
        }
        .onDisappear { model.cancel() }
        // The verdict (and whether Request exists at all) arrives after the sheet opens.
        .onChange(of: model.requestIsDefaultFocus) {
            focus = defaultField
        }
        .onChange(of: model.isRevoked) { _, revoked in
            if revoked { onClose() }
        }
    }

    private var defaultField: Field { model.requestIsDefaultFocus ? .request : .close }

    @ViewBuilder
    private var streamRow: some View {
        switch model.stream {
        case .scanning:
            HStack(spacing: 12) {
                ProgressView()
                Text("Reading this stream…")
            }
            .accessibilityElement(children: .combine)
        case .known(let info):
            if let summary = IPTVBetterVersionTarget.streamSummary(info) {
                Text("This stream: \(summary)")
            } else {
                Text("Couldn't read this stream's quality")
            }
        case .unknown:
            Text("Couldn't read this stream's quality")
        }
    }

    private var targetText: LocalizedStringKey {
        model.target.kind == .movie
            ? "Your target: 4K · lossless or Atmos audio"
            : "Your target: 1080p · 5.1 surround"
    }

    @ViewBuilder
    private var verdictRow: some View {
        switch model.verdict {
        case .belowTarget:
            Label("A better version is worth requesting", systemImage: "arrow.up.circle")
        case .meetsTarget:
            Label("This stream already meets your target", systemImage: "checkmark.circle")
        case .unknown:
            EmptyView()
        }
    }

    @ViewBuilder
    private var seerrRow: some View {
        switch model.seerr {
        case .checking:
            EmptyView()
        case .failed:
            Text("Couldn't check Seerr")
                .foregroundStyle(.secondary)
        case .inLibrary:
            Label("Already in your library", systemImage: "checkmark.circle.fill")
        case .status(let presentation):
            switch presentation {
            case .request:
                EmptyView()
            case .requested:
                Label {
                    Text(presentation.heroCTA.requestStatusTitle)
                } icon: {
                    Image(systemName: presentation.heroCTA.requestStatusSystemImage)
                }
            case .downloading(let progress):
                Label(
                    "Downloading \(Int((progress * 100).rounded())) percent",
                    systemImage: "arrow.down.circle"
                )
            }
        }
    }
}
#endif
