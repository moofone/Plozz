#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

/// Compact, glass-styled non-intrusive countdown banner displayed during playback
/// when background discovery finds one or more higher-quality playable copies or
/// request/upgrade actions.
public struct BetterVersionCountdownBanner: View {
    private enum BannerAction: Hashable {
        case playNow
        case viewOptions
        case dismiss
    }

    let model: PlayerBetterVersionModel
    let onPlayPause: (() -> Void)?

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedAction: BannerAction?

    public init(
        model: PlayerBetterVersionModel,
        onPlayPause: (() -> Void)? = nil
    ) {
        self.model = model
        self.onPlayPause = onPlayPause
    }

    private var topCandidate: BetterVersionCandidate? {
        model.topCandidates.first
    }

    private var singlePlayableCandidate: BetterVersionCandidate? {
        let playable = model.topCandidates.filter(\.isPlayableNow)
        guard playable.count == 1, let first = playable.first else { return nil }
        return first
    }

    public var body: some View {
        bannerContent
            .padding(PlozzTheme.Spacing.medium)
            .frame(maxWidth: bannerMaxWidth, alignment: .leading)
            .modifier(BetterVersionBannerSurface())
            .onChange(of: focusedAction) { _, newValue in
                if newValue != nil {
                    model.pauseCountdown()
                }
            }
            #if os(tvOS)
            .onChange(of: model.isBannerFocused, initial: true) { _, isFocused in
                if isFocused {
                    focusedAction = singlePlayableCandidate != nil ? .playNow : .viewOptions
                    model.pauseCountdown()
                } else {
                    focusedAction = nil
                }
            }
            .onExitCommand {
                model.dismissAutomaticPrompt()
            }
            .onMoveCommand { direction in
                if direction == .down {
                    model.dismissAutomaticPrompt()
                }
            }
            .onPlayPauseCommand {
                onPlayPause?()
            }
            #endif
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("better-version-banner")
    }

    private var bannerMaxWidth: CGFloat {
        #if os(tvOS)
        640
        #else
        420
        #endif
    }

    private var bannerContent: some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.small) {
            headerRow
            if let top = topCandidate {
                candidateSummary(top)
            }
            actionRow
        }
    }

    private var headerRow: some View {
        HStack(spacing: PlozzTheme.Spacing.xSmall) {
            Image(systemName: "sparkles")
                .foregroundStyle(palette.accent)
            Text("Better Version Available")
                .font(.headline)
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
            Spacer(minLength: PlozzTheme.Spacing.small)
            if let remaining = model.remainingCountdownSeconds {
                countdownBadge(remaining: remaining)
            }
        }
    }

    private func countdownBadge(remaining: Int) -> some View {
        let total = max(1, model.totalCountdownSeconds)
        let fraction = min(1, max(0, Double(remaining) / Double(total)))
        let formatted = Duration.seconds(remaining).formatted(
            .units(allowed: [.seconds], width: .narrow)
        )
        return HStack(spacing: PlozzTheme.Spacing.xxSmall) {
            ZStack {
                Circle()
                    .stroke(palette.secondaryText.opacity(0.25), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(
                        palette.accent,
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .linear(duration: 0.25), value: fraction)
            }
            .frame(width: PlozzTheme.Spacing.medium, height: PlozzTheme.Spacing.medium)
            Text(verbatim: formatted)
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityHidden(true)
    }

    private func candidateSummary(_ candidate: BetterVersionCandidate) -> some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.xxSmall) {
            HStack(spacing: PlozzTheme.Spacing.xSmall) {
                Text(verbatim: candidate.sourceDisplayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                if !candidate.qualitySummary.isEmpty {
                    Text(verbatim: "·")
                        .font(.subheadline)
                        .foregroundStyle(palette.tertiaryText)
                    Text(verbatim: candidate.qualitySummary)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
            }
            Text(candidate.detailReason)
                .font(.caption)
                .foregroundStyle(palette.tertiaryText)
                .lineLimit(1)
        }
    }

    private var actionRow: some View {
        HStack(spacing: PlozzTheme.Spacing.small) {
            if let quickPlay = singlePlayableCandidate {
                Button("Play Now") {
                    model.pauseCountdown()
                    model.isBannerFocused = false
                    model.isPromptVisible = false
                    model.onSelectCandidate?(quickPlay)
                }
                .plozzActionButton(role: .primary)
                .focused($focusedAction, equals: .playNow)
                .accessibilityIdentifier("better-version-banner-play-now")
            }
            Button("View Options") {
                model.openDialog()
            }
            .plozzActionButton(role: singlePlayableCandidate == nil ? .primary : .secondary)
            .focused($focusedAction, equals: .viewOptions)
            .accessibilityIdentifier("better-version-banner-view-options")

            Button("Dismiss") {
                model.dismissAutomaticPrompt()
            }
            .plozzActionButton(role: .secondary)
            .focused($focusedAction, equals: .dismiss)
            .accessibilityIdentifier("better-version-banner-dismiss")
        }
        .plozzFocusSection()
    }
}

/// Full grouped dialog presenting discovered playable upgrades per source alongside
/// Seerr and Radarr/Sonarr request/upgrade actions.
public struct BetterVersionSelectionSheet: View {
    let model: PlayerBetterVersionModel

    @Environment(\.themePalette) private var palette
    @FocusState private var focusedCandidateID: String?

    public init(model: PlayerBetterVersionModel) {
        self.model = model
    }

    public var body: some View {
        #if os(tvOS)
        tvOSBody
        #else
        mobileBody
        #endif
    }

    #if os(tvOS)
    private var tvOSBody: some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.large) {
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.xSmall) {
                Text("Better Version")
                    .font(.title2.bold())
                    .foregroundStyle(palette.primaryText)
                    .accessibilityAddTraits(.isHeader)
                streamAndTargetHeader
            }

            ScrollView {
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.large) {
                    if let statusMessage = model.statusMessage {
                        statusBanner(statusMessage)
                    }
                    mainContent
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, PlozzTheme.Spacing.xSmall)
            }
            .scrollIndicators(.hidden)

            HStack(spacing: PlozzTheme.Spacing.medium) {
                Button("Search Again") {
                    model.onRequestManualSearch?()
                }
                .plozzActionButton(role: .secondary)
                .disabled(model.phase == .searching)
                .accessibilityIdentifier("better-version-search-again")

                Button("Close") {
                    model.closeDialog()
                }
                .plozzActionButton(role: .secondary)
                .accessibilityIdentifier("better-version-close")
            }
            .plozzFocusSection()
        }
        .padding(PlozzTheme.Spacing.xLarge)
        .onExitCommand { model.closeDialog() }
        .onChange(of: model.topCandidates.first?.id, initial: true) { _, firstID in
            if focusedCandidateID == nil, let firstID {
                focusedCandidateID = firstID
            }
        }
    }
    #else
    private var mobileBody: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.large) {
                    streamAndTargetHeader
                    if let statusMessage = model.statusMessage {
                        statusBanner(statusMessage)
                    }
                    mainContent
                }
                .padding(PlozzTheme.Spacing.large)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .navigationTitle("Better Version")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { model.closeDialog() }
                        .accessibilityIdentifier("better-version-close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Search Again") { model.onRequestManualSearch?() }
                        .disabled(model.phase == .searching)
                        .accessibilityIdentifier("better-version-search-again")
                }
            }
        }
        .tint(palette.accent)
    }
    #endif

    private var streamAndTargetHeader: some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.xSmall) {
            HStack(spacing: PlozzTheme.Spacing.xSmall) {
                Text("Currently Playing")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                if let summary = model.result?.currentQuality.technicalSummary, !summary.isEmpty {
                    Text(verbatim: summary)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                } else if model.phase == .searching {
                    Text("Measuring stream…")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    Text("Unknown quality")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                }
            }

            if let target = model.result?.target {
                targetSummaryRow(target)
            }
        }
    }

    private func targetSummaryRow(_ target: BetterVersionQualityTarget) -> some View {
        HStack(spacing: PlozzTheme.Spacing.xSmall) {
            Text("Quality Target")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.tertiaryText)
            Text(target.video.title)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            if let audioFormat = target.audio.formatName {
                Text(verbatim: "·")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
                Text(verbatim: audioFormat)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            if target.preferHDR {
                Text(verbatim: "·")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
                Text(verbatim: "HDR")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            if target.excludeDiscImages {
                Text(verbatim: "·")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
                Text("No ISO")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private func statusBanner(_ message: LocalizedStringResource) -> some View {
        HStack(spacing: PlozzTheme.Spacing.xSmall) {
            Image(systemName: "info.circle")
                .foregroundStyle(palette.accent)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(palette.primaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(PlozzTheme.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control, style: .continuous)
                .fill(palette.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var mainContent: some View {
        if model.phase == .searching || model.phase == .idle {
            HStack(spacing: PlozzTheme.Spacing.small) {
                ProgressView()
                Text("Searching sources and Seerr…")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.vertical, PlozzTheme.Spacing.large)
            .frame(maxWidth: .infinity, alignment: .center)
        } else if let result = model.result, model.hasBetterOptions {
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.large) {
                ForEach(result.groups) { group in
                    sourceGroupSection(group)
                }
            }
        } else {
            VStack(spacing: PlozzTheme.Spacing.small) {
                Image(systemName: "checkmark.circle")
                    .font(.title2)
                    .foregroundStyle(palette.secondaryText)
                Text("This is already the best matching version found.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, PlozzTheme.Spacing.large)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func sourceGroupSection(_ group: BetterVersionSourceGroup) -> some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.small) {
            Text(verbatim: group.displayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.small) {
                ForEach(group.candidates) { candidate in
                    candidateRow(candidate)
                }
            }
        }
    }

    private func candidateRow(_ candidate: BetterVersionCandidate) -> some View {
        let isSubmitting = model.submittingCandidateID == candidate.id
        return Button {
            model.onSelectCandidate?(candidate)
        } label: {
            HStack(spacing: PlozzTheme.Spacing.medium) {
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.xxSmall) {
                    Text(verbatim: candidate.sourceDisplayName)
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    if !candidate.qualitySummary.isEmpty {
                        Text(verbatim: candidate.qualitySummary)
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(2)
                    }
                    Text(candidate.detailReason)
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(2)
                }
                Spacer(minLength: PlozzTheme.Spacing.small)
                if isSubmitting {
                    ProgressView()
                } else {
                    Text(Self.actionLabel(for: candidate))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(candidate.isPlayableNow ? palette.onAccent : palette.primaryText)
                        .padding(.horizontal, PlozzTheme.Spacing.small)
                        .padding(.vertical, PlozzTheme.Spacing.xSmall)
                        .background(
                            Capsule(style: .continuous)
                                .fill(candidate.isPlayableNow ? palette.accent : palette.cardSurface)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    candidate.isPlayableNow ? .clear : palette.cardBorder,
                                    lineWidth: 1
                                )
                        )
                }
            }
            .padding(PlozzTheme.Spacing.medium)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control, style: .continuous)
                    .fill(palette.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .disabled(model.submittingCandidateID != nil)
        .focused($focusedCandidateID, equals: candidate.id)
        .accessibilityIdentifier("better-version-candidate-\(candidate.id)")
    }

    private static func actionLabel(for candidate: BetterVersionCandidate) -> LocalizedStringResource {
        switch candidate.action {
        case .playCopy:
            return "Play & Resume"
        case .requestSeer:
            return candidate.replacesExisting ? "Request & Replace" : "Request"
        case .triggerArrUpgrade:
            return "Search for Upgrade"
        }
    }
}

private struct BetterVersionBannerSurface: ViewModifier {
    func body(content: Content) -> some View {
        #if canImport(UIKit)
        content.modifier(PanelGlassBackground(cornerRadius: PlozzTheme.Metrics.Radius.panel))
        #else
        content.plozzSurface(.overlay, cornerRadius: PlozzTheme.Metrics.Radius.panel)
        #endif
    }
}

extension View {
    /// Presents the Better Version selection dialog cleanly on both tvOS (keeping
    /// the full-screen playback owner mounted and suspending UIKit remote input via
    /// `.disabled(true)`) and iOS (native `.plozzSheet`).
    @ViewBuilder
    func betterVersionSelectionSheet(
        isPresented: Binding<Bool>,
        model: PlayerBetterVersionModel
    ) -> some View {
        #if os(tvOS)
        self
            .disabled(isPresented.wrappedValue)
            .accessibilityHidden(isPresented.wrappedValue)
            .overlay {
                if isPresented.wrappedValue {
                    GeometryReader { geometry in
                        ZStack {
                            PlozzDialogBackdrop()
                            BetterVersionSelectionSheet(model: model)
                                .frame(width: min(1_100, max(0, geometry.size.width - 64)))
                                .plozzSurface(.overlay, cornerRadius: 32)
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("better-version-dialog")
                                .frame(maxHeight: min(860, max(0, geometry.size.height - 64)))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        #else
        self.plozzSheet(isPresented: isPresented) {
            BetterVersionSelectionSheet(model: model)
        }
        #endif
    }
}
#endif
