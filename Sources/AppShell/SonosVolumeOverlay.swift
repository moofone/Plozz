#if os(tvOS)
import CoreModels
import CoreUI
import FeaturePlayback
import SonosControl
import SwiftUI
import UIKit

public extension View {
    /// Shows the opted-in Sonos speaker's real volume and input format above
    /// everything in Plozz, including full-screen playback. Inert when the
    /// feature is off.
    func sonosVolumeOverlay() -> some View {
        modifier(SonosOverlayModifier())
    }
}

public extension View {
    /// Tells the Sonos display what this player is sending (unchanged or
    /// re-encoded) and which of its own audio options are on. Reads the player
    /// only; never changes it. Inert when the feature is off.
    func sonosPlaybackAudio(from viewModel: PlayerViewModel) -> some View {
        task(id: ObjectIdentifier(viewModel)) {
            let service = SonosVolumeService.shared
            while !Task.isCancelled {
                if service.isActive {
                    service.playbackAudioChanged(SonosPlaybackAudio(
                        delivery: viewModel.engineLiveTelemetry?.audioDelivery.map(SonosPlaybackAudio.Delivery.init),
                        playerDelaySeconds: viewModel.controls.audioDelaySeconds,
                        playerDialogueEnhancement: viewModel.controls.dialogEnhanceEnabled
                    ))
                }
                try? await Task.sleep(for: SonosVolumeService.pollInterval)
            }
        }
    }
}

private extension SonosPlaybackAudio.Delivery {
    init(_ delivery: EngineAudioDelivery) {
        switch delivery {
        case .streamCopy: self = .unchanged
        case .bridged: self = .reencoded
        case .decoded: self = .decoded
        case .playerManaged: self = .systemPlayer
        case .noAudioInSource, .droppedNoPipeline: self = .silent
        }
    }
}

public extension View {
    /// Hands the app's resolved theme to the Sonos overlay, which lives in its
    /// own window and so cannot inherit it from the environment.
    func sonosOverlayPalette(_ palette: ThemePalette) -> some View {
        onChange(of: palette, initial: true) { _, palette in
            SonosOverlayTheme.shared.palette = palette
        }
    }
}

@MainActor
@Observable
final class SonosOverlayTheme {
    static let shared = SonosOverlayTheme()
    var palette: ThemePalette = .dark
}

private struct SonosOverlayModifier: ViewModifier {
    func body(content: Content) -> some View {
        let service = SonosVolumeService.shared
        content
            .background(SonosOverlayInstaller(service: service).frame(width: 0, height: 0))
            .background(SonosScenePhaseRelay(service: service).frame(width: 0, height: 0))
    }
}

/// Polling follows the scene: nothing is read while Plozz is in the background.
private struct SonosScenePhaseRelay: View {
    let service: SonosVolumeService
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .onChange(of: scenePhase, initial: true) { _, phase in
                service.setAppActive(phase == .active)
                if phase == .background { restoreBeforeSuspension() }
            }
            // The speaker's Night Sound replaces Reduce Loud Sounds in the player's
            // Audio menu. The player is only told; tvOS is left as it is.
            .onChange(of: service.settings.speakerHasNightSound, initial: true) { _, hasNightSound in
                PlayerSystemAudio.speakerHasNightMode = hasNightSound
            }
    }
}

extension SonosScenePhaseRelay {
    /// The Apple TV is going to sleep or another app took over: put the
    /// speaker's settings back while tvOS still lets us run. The background
    /// task buys the few hundred milliseconds the local requests need.
    private func restoreBeforeSuspension() {
        let application = UIApplication.shared
        var assertion = UIBackgroundTaskIdentifier.invalid
        assertion = application.beginBackgroundTask(withName: "Sonos restore") {
            application.endBackgroundTask(assertion)
            assertion = .invalid
        }
        let work = service.appWillSuspend()
        Task { @MainActor in
            await work.value
            if assertion != .invalid { application.endBackgroundTask(assertion) }
        }
    }
}

/// The overlay lives in its own window so it draws over full-screen covers
/// (the player). The window never becomes key and ignores all input, so it
/// cannot take focus or swallow a remote press.
private struct SonosOverlayInstaller: UIViewRepresentable {
    let service: SonosVolumeService

    func makeCoordinator() -> Coordinator { Coordinator(service: service) }

    func makeUIView(context: Context) -> WindowProbe {
        let probe = WindowProbe()
        probe.isUserInteractionEnabled = false
        probe.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window?.windowScene)
        }
        return probe
    }

    func updateUIView(_ view: WindowProbe, context: Context) {}

    static func dismantleUIView(_ view: WindowProbe, coordinator: Coordinator) {
        view.onWindowChange = nil
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        let service: SonosVolumeService
        private var window: UIWindow?

        init(service: SonosVolumeService) { self.service = service }

        func attach(to scene: UIWindowScene?) {
            guard let scene, window?.windowScene !== scene else { return }
            detach()
            let window = PassiveWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.backgroundColor = .clear
            window.isUserInteractionEnabled = false
            let host = UIHostingController(rootView: SonosOverlayView(service: service, theme: .shared))
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            window.rootViewController = host
            window.isHidden = false
            self.window = window
        }

        func detach() {
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }
    }

    final class WindowProbe: UIView {
        var onWindowChange: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window)
        }
    }

    private final class PassiveWindow: UIWindow {
        override var canBecomeKey: Bool { false }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    }
}

/// Speaker feedback, drawn as the app's own transient status: the same toast
/// surface, type, bottom-centre placement, fade and timing as
/// `TransientStatusView`, and the player's volume symbol and level track.
struct SonosOverlayView: View {
    /// Warnings stay up as long as the player's own notices do.
    static let warningDuration: Duration = .seconds(5)

    let service: SonosVolumeService
    let theme: SonosOverlayTheme
    @State private var isShowingChange = false
    @State private var hideTask: Task<Void, Never>?

    private var state: SonosSpeakerState { service.controller.state }
    private var palette: ThemePalette { theme.palette }

    var body: some View {
        ZStack {
            if service.isActive, isShowingChange, state.isReachable, let volume = state.volume {
                VStack(spacing: TransientStatusLayout.controlSpacing) {
                    if service.stacking.contains(.delay) {
                        SonosStatusToast(palette: palette, icon: "exclamationmark.triangle", text: Self.delayWarning)
                    }
                    if service.stacking.contains(.dialogue) {
                        SonosStatusToast(palette: palette, icon: "exclamationmark.triangle", text: Self.dialogueWarning)
                    }
                    SonosVolumeToast(
                        palette: palette,
                        room: service.settings.speaker?.roomName ?? "",
                        volume: volume,
                        isMuted: state.isMuted == true,
                        format: state.inputFormat,
                        delivery: service.playbackAudio?.delivery
                    )
                }
                .padding(.bottom, TransientStatusLayout.bottomPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .transition(.opacity)
            } else if service.isActive, service.settings.formatDisplay == .always,
                      state.isReachable, let format = state.inputFormat {
                // A standing label, so it keeps out of the way of the toasts,
                // subtitles and transport at the bottom.
                Text(verbatim: format.label)
                    .font(SonosStatusToast.font)
                    .lineLimit(1)
                    .foregroundStyle(palette.primaryText)
                    .transientStatusSurface(palette: palette)
                    .padding(.top, 50)
                    .padding(.trailing, 80)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.opacity)
            }
        }
        .onChange(of: service.announcement) { _, announcement in
            guard let announcement else { return }
            show(announcement.reason)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static let delayWarning: LocalizedStringResource = "Audio Delay and Sonos TV Dialog Sync are both on"
    static let dialogueWarning: LocalizedStringResource = "Dialogue Enhancement and Sonos Speech enhancement are both on"

    private func show(_ reason: SonosVolumeService.Announcement.Reason) {
        withAnimation(.easeInOut(duration: TransientStatusPresenter.presentationAnimationDuration)) {
            isShowingChange = true
        }
        speak(reason)
        hideTask?.cancel()
        let duration = reason == .stacking ? Self.warningDuration : TransientStatusPresenter.defaultDisplayDuration
        hideTask = Task {
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: TransientStatusPresenter.dismissalAnimationDuration)) {
                isShowingChange = false
            }
        }
    }

    /// The toast is hidden from VoiceOver and spoken instead, as the app's
    /// other transient statuses are.
    private func speak(_ reason: SonosVolumeService.Announcement.Reason) {
        let text: String
        switch reason {
        case .volume:
            guard let volume = state.volume else { return }
            text = state.isMuted == true
                ? String(localized: "Sonos muted")  // l10n:content — resolved to be spoken now
                : String(localized: "Sonos volume \(volume)")  // l10n:content — resolved to be spoken now
        case .format:
            guard let format = state.inputFormat else { return }
            text = format.label
        case .stacking:
            let warnings = [
                service.stacking.contains(.delay) ? Self.delayWarning : nil,
                service.stacking.contains(.dialogue) ? Self.dialogueWarning : nil,
            ]
            text = warnings.compactMap { $0.map { String(localized: $0) } }  // l10n:content — resolved to be spoken now
                .joined(separator: ". ")
        }
        guard !text.isEmpty else { return }
        AccessibilityNotification.Announcement(text).post()
    }
}

/// One line of feedback in the app's toast style.
private struct SonosStatusToast: View {
    static let font = Font.system(size: 22, weight: .semibold)

    let palette: ThemePalette
    let icon: String
    let text: LocalizedStringResource

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 22, height: 22)
            Text(text)
        }
        .font(Self.font)
        .foregroundStyle(palette.primaryText)
        .transientStatusSurface(palette: palette)
    }
}

private struct SonosVolumeToast: View {
    let palette: ThemePalette
    let room: String
    let volume: Int
    let isMuted: Bool
    let format: SonosInputFormat?
    let delivery: SonosPlaybackAudio.Delivery?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 22, height: 22)
                Text(verbatim: room).lineLimit(1)
                levelTrack
                Group {
                    if isMuted {
                        Text("Muted", comment: "Sonos volume overlay: the speaker is muted.")
                    } else {
                        Text(verbatim: "\(volume)").monospacedDigit()
                    }
                }
            }
            .font(SonosStatusToast.font)
            .foregroundStyle(palette.primaryText)
            if hasDetail {
                HStack(spacing: 6) {
                    if let format, format.hasSignal { Text(verbatim: format.label) }
                    if let format, format.hasSignal, delivery != nil { Text(verbatim: "·") }
                    if let delivery { deliveryText(delivery) }
                }
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            }
        }
        .transientStatusSurface(palette: palette)
    }

    private var hasDetail: Bool { format?.hasSignal == true || delivery != nil }

    /// The player's level track: a capsule with a brighter fill.
    private var levelTrack: some View {
        Capsule()
            .fill(palette.primaryText.opacity(0.22))
            .frame(width: 200, height: 8)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(palette.primaryText.opacity(isMuted ? 0.3 : 0.9))
                    .frame(width: 200 * CGFloat(min(max(volume, 0), 100)) / 100)
            }
            .clipShape(Capsule())
    }

    private func deliveryText(_ delivery: SonosPlaybackAudio.Delivery) -> Text {
        switch delivery {
        case .unchanged:
            Text("Plozz: audio sent unchanged", comment: "Sonos overlay: Plozz passes the source audio through untouched.")
        case .reencoded:
            Text("Plozz: audio re-encoded", comment: "Sonos overlay: Plozz decodes and re-encodes the audio before sending it.")
        case .decoded:
            Text("Plozz: audio decoded to PCM", comment: "Sonos overlay: Plozz decodes the audio itself.")
        case .systemPlayer:
            Text("Plozz: audio handled by Apple TV", comment: "Sonos overlay: the system player delivers the audio.")
        case .silent:
            Text("Plozz: no audio sent", comment: "Sonos overlay: the player is sending no audio.")
        }
    }
}
#endif
