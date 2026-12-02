@testable import CoreUI
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV

/// The quick menu tray's focus wiring, hosted with the real tray, heading pill and
/// transition function: focus enters the tray and stays in it, moves between its
/// entries, and returns to the heading when the tray closes. The guide is a stand-in
/// with the same scope, disabling and presentation layer as `LiveTVPrototypeView`.
@MainActor
final class LiveTVGlassQuickMenuHostedTests: XCTestCase {
    func testTrayTakesFocusKeepsItInsideAndReturnsItToTheHeading() async throws {
        let (window, previous) = try await makeWindow()
        let model = QuickMenuFixtureModel()
        let host = UIHostingController(rootView: QuickMenuFixture(model: model))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        /// The focused item's frame in window coordinates.
        func focusedFrame() -> CGRect? {
            guard let item = system.focusedItem else { return nil }
            let space: UICoordinateSpace = item.focusItemContainer?.coordinateSpace ?? window.coordinateSpace
            return space.convert(item.frame, to: window.coordinateSpace)
        }
        func settle(until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        // The tray sits at x 114..., y 275.5...; the guide stand-in is the 130 pt inset column above it.
        let trayRegion = CGRect(x: 100, y: 275, width: 800, height: 450)
        let headingRegion = CGRect(x: 100, y: 100, width: 600, height: 150)

        for _ in 0..<50 where system.focusedItem == nil {
            window.layoutIfNeeded()
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertTrue(focusedFrame().map { !trayRegion.contains($0) } ?? false)

        model.apply(.toggleQuickMenu)
        try await settle { focusedFrame().map(trayRegion.contains) == true }
        XCTAssertTrue(focusedFrame().map(trayRegion.contains) ?? false,
                      "Opening the tray moves focus into it, got \(String(describing: focusedFrame()))")

        let open = XCTAttachment(image: DetailTransitionSnapshot.image(of: window))
        open.name = "Quick menu tray open (fixture)"
        open.lifetime = .keepAlways
        add(open)

        // Asking the engine to move focus back to the (disabled) guide must not take it out of the tray.
        system.requestFocusUpdate(to: host.view)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(focusedFrame().map(trayRegion.contains) ?? false, "Focus must not escape to the guide")

        model.apply(.back)
        try await settle { focusedFrame().map(headingRegion.contains) == true }
        XCTAssertEqual(model.presentation, .none)
        XCTAssertTrue(focusedFrame().map(headingRegion.contains) ?? false,
                      "Back closes the tray and refocuses the heading, got \(String(describing: focusedFrame()))")
    }

    private func makeWindow() async throws -> (UIWindow, UIWindow?) {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        return (window, previous)
    }
}

@MainActor @Observable
private final class QuickMenuFixtureModel {
    var presentation = LiveTVPrototypeGlassPresentation.none
    var returnsFocusToHeading = false
    var resetCount = 0

    func apply(_ event: LiveTVPrototypeGlassEvent) {
        let previous = presentation
        guard let next = previous.applying(event, canPresent: true) else { return }
        presentation = next
        if next == .none {
            returnsFocusToHeading = previous.focusReturn == .heading
            resetCount += 1
        }
    }
}

private struct QuickMenuFixture: View {
    let model: QuickMenuFixtureModel
    @Namespace private var scope
    @Environment(\.resetFocus) private var resetFocus

    private var inputs: PrototypeGlassHeroInputs {
        PrototypeGlassHeroInputs(
            headingTitle: "All Channels", headingCount: "1.5k",
            isHeadingOpen: model.presentation == .quickMenu,
            openHeading: { model.apply(.toggleQuickMenu) },
            focusScope: scope, prefersFocus: model.returnsFocusToHeading,
            isPlaying: false, now: Date(), isFavorite: false, toggleFavorite: {}, multiview: nil, info: {})
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [.blue, .orange], startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 24) {
                PrototypeGlassHeading(inputs: inputs)
                    .opacity(model.presentation == .quickMenu ? 0 : 1)
                Button("Guide A") {}.accessibilityLabel("Guide A")
                Button("Guide B") {}.accessibilityLabel("Guide B")
            }
            .padding(130)
            .focusSection()
            .focusScope(scope)
            .disabled(model.presentation.trapsFocus)
            LiveTVPrototypeGlassScrim(dimming: model.presentation.dimming, reduceTransparency: false)
            if model.presentation == .quickMenu {
                LiveTVGlassQuickMenu(
                    entries: [
                        .init(id: "all", kind: .allChannels, title: "All Channels", count: "1.5k", isSelected: true),
                        .init(id: "search", kind: .tool, title: "Search", icon: "magnifyingglass"),
                        .init(id: "multiview", kind: .tool, title: "Multiview", icon: "square.grid.2x2")
                    ],
                    headingWidth: 200,
                    heading: AnyView(PrototypeGlassHeading(inputs: inputs)),
                    onSelect: { _ in model.apply(.close) },
                    onClose: { model.apply(.back) })
                .position(x: 114 + 280, y: 275.5 + 200)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: model.resetCount) { _, _ in
            Task { @MainActor in
                await Task.yield()
                resetFocus(in: scope)
            }
        }
    }
}
