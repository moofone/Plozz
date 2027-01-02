@testable import AppShell
import CoreModels
@testable import CoreUI
import FeatureHomeCore
@testable import FeatureSearch
import Observation
import SwiftUI
import UIKit
import XCTest

@MainActor
final class PinnedSearchLayoutHostedTests: XCTestCase {
    func testDiscoverPosterRemainsVisibleThroughBothEdgesOfTheSearchViewport() async throws {
        try await waitFor { UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive } }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "DiscoverScroll.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DiscoverBrowseModel(store: .init(defaults: defaults), isCurrent: { true }) { feed, _ in
            .init(items: [.init(id: feed.rawValue, title: feed.rawValue, kind: .movie)], nextPage: nil)
        }
        let browse = DiscoverBrowseView(model: model, embeddedInSearch: true) { feed, items, _, _ in
            MediaRowView(title: Text(feed.title), items: items, onSelect: { _ in })
        }
        let host = UIHostingController(rootView: browse.frame(height: 340))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        func poster(_ feed: DiscoverFeed) -> NativePosterButton? {
            views(window).compactMap { $0 as? NativePosterButton }.first { $0.accessibilityLabel == feed.rawValue }
        }
        try await waitFor { poster(.trending) != nil && model.rows.allSatisfy { !$0.items.isEmpty } }
        let first = try XCTUnwrap(poster(.trending))
        let scroll = try XCTUnwrap(views(window).compactMap { $0 as? UIScrollView }.first {
            $0.contentSize.height > $0.bounds.height + 200 && first.isDescendant(of: $0)
        })
        scroll.setContentOffset(CGPoint(x: 0, y: (scroll.contentSize.height - scroll.bounds.height) / 2), animated: false)
        try await waitFor { poster(.upcomingMovies) != nil }
        let card = try XCTUnwrap(poster(.upcomingMovies))
        let frame = card.convert(card.bounds, to: window)
        let start = scroll.contentOffset.y
        let marker = CALayer()
        marker.frame = card.bounds
        marker.backgroundColor = UIColor.magenta.cgColor
        marker.zPosition = 100
        card.layer.addSublayer(marker)
        let top = start + frame.maxY - 12
        let bottom = start + frame.minY - window.bounds.maxY + 12
        for offset in [bottom, start, top, start, bottom] {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            let current = try XCTUnwrap(poster(.upcomingMovies), "A partially visible card was culled at offset \(offset)")
            XCTAssertIdentical(current, card)
            let actual = current.convert(current.bounds, to: window)
            XCTAssertEqual(actual.maxY, frame.maxY - (offset - start), accuracy: 2)
            let visible = actual.intersection(window.bounds)
            guard !visible.isEmpty else { return XCTFail("Expected part of the card inside the window at \(offset)") }
            let rgba = try renderedPixel(in: window, at: CGPoint(x: visible.midX, y: visible.midY))
            XCTAssertTrue(rgba[0] > 180 && rgba[1] < 80 && rgba[2] > 180, "Card not drawn at \(visible), sample \(rgba)")
        }
    }

    private func renderedPixel(in window: UIWindow, at point: CGPoint) throws -> [UInt8] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let pixel = CGRect(x: 0, y: 0, width: 1, height: 1)
        let image = UIGraphicsImageRenderer(bounds: pixel, format: format).image { context in
            context.cgContext.translateBy(x: -point.x, y: -point.y)
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let sample = try XCTUnwrap(image.cgImage)
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(sample, in: pixel)
        }
        return rgba
    }

    func testDictationBeforeMountIsOneShotAndDoesNotCrossProfiles() throws {
        let inbox = TVSearchIntentInbox()
        inbox.submit("first title")
        let first = try XCTUnwrap(inbox.pending?.id)
        inbox.submit("  replacement  ")
        inbox.submit(" \n ")
        let latest = try XCTUnwrap(inbox.pending?.id)
        XCTAssertNil(inbox.take(id: first, for: "viewer"))
        XCTAssertEqual(inbox.take(id: latest, for: "viewer"), "replacement")
        XCTAssertNil(inbox.take(id: latest, for: "viewer"))
        inbox.submit("private title")
        let previousViewer = try XCTUnwrap(inbox.pending?.id)
        XCTAssertNil(inbox.take(id: previousViewer, for: "another viewer"))
        XCTAssertNil(inbox.pending)
    }

    func testSubmittedTermWaitsForSearchToReturnToTheForeground() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        fixture.model.path.append(1)
        try await waitFor { fixture.model.detailView?.window === fixture.window }
        fixture.model.submittedTerm = "A different title"
        XCTAssertEqual(fixture.model.search.query, "Movie")
        fixture.model.path.removeLast()
        try await waitFor {
            fixture.model.submittedTerm == nil && self.searchBar(in: fixture.window)?.text == "A different title"
        }

        XCTAssertEqual(fixture.model.search.query, "A different title")
    }

    func testSearchPosterTellsWhetherItCanBeRequested() async throws {
        for mark in [MediaLibraryMark.notInLibrary, .requestable, .requested] {
            let fixture = try await makeFixture(seerConnected: mark != .notInLibrary)
            defer { fixture.close() }
            if mark == .requested { fixture.model.search.query = "Mov" }
            let status = String(localized: mark.accessibilityLabel)
            try await waitFor {
                guard let card = self.poster("Movie", in: fixture.window),
                      card.accessibilityValue?.hasSuffix(status) == true else {
                    return false
                }
                return true
            }
            let card = try XCTUnwrap(poster("Movie", in: fixture.window))
            XCTAssertTrue(card.canBecomeFocused)
            XCTAssertTrue(card.accessibilityValue?.hasSuffix(status) == true, "\(mark): \(card.accessibilityValue ?? "")")
        }
    }

    func testStudioSearchOpensFocusableMovieDirectlyFromTopResults() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        fixture.model.search.query = "Pixar"
        func movie() -> NativeTVLibraryCell? {
            poster("Up", in: fixture.window).flatMap {
                $0.canBecomeFocused && fixture.window.bounds.intersects($0.convert($0.bounds, to: fixture.window)) ? $0 : nil
            }
        }
        try await waitFor { movie() != nil }
        let bar = try XCTUnwrap(searchBar(in: fixture.window))
        XCTAssertFalse(bar.showsScopeBar)
        let card = try XCTUnwrap(movie())
        let results = try XCTUnwrap(sequence(first: card as UIView, next: \.superview).lazy.compactMap { $0 as? UICollectionView }.first)
        results.delegate?.collectionView?(results, didSelectItemAt: try XCTUnwrap(results.indexPath(for: card)))
        try await waitFor { fixture.model.detailView?.window === fixture.window }
        fixture.model.path.removeLast()
        try await waitFor { self.searchBar(in: fixture.window)?.text == "Pixar" }
    }

    func testSearchHeaderDoesNotMoveTheNavigationContainerWhenChromeHides() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let navigation = try XCTUnwrap(navigationController(in: fixture.host))
        let initial = navigation.view.convert(navigation.view.bounds, to: fixture.window)
        let search = try XCTUnwrap(searchBar(in: fixture.window))
        let searchFrame = try await settledFrame(of: search, in: fixture.window)

        fixture.model.chrome.setStackDepth(1)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(navigation.view.convert(navigation.view.bounds, to: fixture.window), initial)
        XCTAssertEqual(search.convert(search.bounds, to: fixture.window), searchFrame)

        fixture.model.chrome.setStackDepth(0)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(navigation.view.convert(navigation.view.bounds, to: fixture.window), initial)
        XCTAssertEqual(search.convert(search.bounds, to: fixture.window), searchFrame)
    }

    func testSearchPushAndPopKeepAStationaryFullScreenContainer() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let navigation = try XCTUnwrap(navigationController(in: fixture.host))
        let search = try XCTUnwrap(searchBar(in: fixture.window))
        let initialSearch = try await settledFrame(of: search, in: fixture.window)
        let initialContainer = navigation.view.convert(navigation.view.bounds, to: fixture.window)
        XCTAssertEqual(initialContainer, fixture.window.bounds)

        for _ in 0..<2 {
            withAnimation { fixture.model.path.append(1) }
            try await sampleContainer(navigation.view, in: fixture.window, expected: initialContainer)
            let detail = try XCTUnwrap(fixture.model.detailView)
            XCTAssertEqual(detail.convert(detail.bounds, to: fixture.window), fixture.window.bounds)
            withAnimation { fixture.model.path.removeLast() }
            try await sampleContainer(navigation.view, in: fixture.window, expected: initialContainer)
            let returned = try XCTUnwrap(searchBar(in: fixture.window))
            XCTAssertEqual(returned.convert(returned.bounds, to: fixture.window), initialSearch)
        }
    }

    func testSearchRootDoesNotReservePinnedHeaderOutsidePinnedShell() async throws {
        let fixture = try await makeFixture(isPinned: false)
        defer { fixture.close() }
        let navigation = try XCTUnwrap(navigationController(in: fixture.host))
        let search = try XCTUnwrap(searchBar(in: fixture.window))
        XCTAssertEqual(navigation.view.convert(navigation.view.bounds, to: fixture.window), fixture.window.bounds)
        XCTAssertEqual(search.convert(search.bounds, to: fixture.window).minY, 60, accuracy: 0.5)
    }

    func testNativeSearchRemainsAboveDiscoverWhenTypingAndClearing() async throws {
        let fixture = try await makeFixture(hasBrowse: true)
        defer { fixture.close() }
        let browse = try XCTUnwrap(fixture.model.browseView)
        XCTAssertTrue(browse.isUserInteractionEnabled)
        try await waitFor { self.searchBar(in: fixture.window)?.bounds.isEmpty == false }
        let bar = try XCTUnwrap(searchBar(in: fixture.window))
        let barFrame = bar.convert(bar.bounds, to: fixture.window)
        let browseFrame = browse.convert(browse.bounds, to: fixture.window)
        // Nothing below has focus yet, so the keyboard is where it starts.
        XCTAssertEqual(barFrame.minY, 60 + NavigationRailMetrics.searchHeaderHeight, accuracy: 0.5)
        XCTAssertGreaterThan(browseFrame.height, 0)
        XCTAssertGreaterThanOrEqual(browseFrame.minY, barFrame.maxY - 1)
        XCTAssertLessThan(browseFrame.minY, fixture.window.bounds.maxY)
        XCTAssertFalse(bar.showsScopeBar)

        fixture.model.search.query = "Movie"
        try await waitFor {
            !browse.isUserInteractionEnabled && self.searchBar(in: fixture.window) != nil
                && fixture.model.search.state.value != nil
        }
        let sections = try XCTUnwrap(fixture.model.search.state.value)
        XCTAssertEqual(SearchSection.results(in: sections, scope: .topResults).map(\.id), ["movie"])
        XCTAssertTrue(SearchSection.scopes(in: sections).contains(.movies))
        XCTAssertFalse(bar.showsScopeBar)
        XCTAssertIdentical(searchBar(in: fixture.window), bar)

        fixture.model.search.query = ""
        try await waitFor { browse.isUserInteractionEnabled && !bar.showsScopeBar }
        XCTAssertIdentical(searchBar(in: fixture.window), bar)
        XCTAssertIdentical(fixture.model.browseView, browse)
        XCTAssertIdentical(browse.window, fixture.window)
    }

    func testBrowsingResultsHidesSearchHeaderChromeAndRestoresOnClear() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        try await waitFor { self.poster("Movie", in: fixture.window) != nil }
        let card = try XCTUnwrap(poster("Movie", in: fixture.window))
        let results = try XCTUnwrap(sequence(first: card as UIView, next: \.superview).lazy.compactMap { $0 as? UICollectionView }.first)
        let bar = try XCTUnwrap(searchBar(in: fixture.window))
        let headers = SearchHeaderChrome.headerViews(for: results)
        XCTAssertFalse(headers.isEmpty, "SearchHeaderChrome must locate UIKit's search header container")
        XCTAssertTrue(
            headers.contains { $0 === bar || bar.isDescendant(of: $0) },
            "Located search header container must include UISearchBar"
        )
        XCTAssertFalse(
            headers.contains { $0 === results || results.isDescendant(of: $0) },
            "Located search header container must never include the results grid"
        )

        _ = card.onRequestFocus?()
        try await waitFor {
            card.isFocused && headers.allSatisfy { !CATransform3DIsIdentity($0.layer.sublayerTransform) }
        }
        for header in headers {
            XCTAssertFalse(CATransform3DIsIdentity(header.layer.sublayerTransform), "Search keyboard/bar must be translated off-screen while browsing movies")
            XCTAssertEqual(header.layer.opacity, 0.012, accuracy: 0.002)
        }

        // Clearing search returns to empty/keyboard state and restores the search header cleanly.
        fixture.model.search.query = ""
        try await waitFor {
            headers.allSatisfy { CATransform3DIsIdentity($0.layer.sublayerTransform) && $0.layer.opacity == 1 }
        }
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    /// These searches open on their results, which take focus and send the keyboard off screen.
    private func settledFrame(of view: UIView, in window: UIWindow) async throws -> CGRect {
        let deadline = ContinuousClock.now + .seconds(5)
        var frame = view.convert(view.bounds, to: window), since = ContinuousClock.now
        while ContinuousClock.now - since < .milliseconds(400), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            let next = view.convert(view.bounds, to: window)
            if next != frame { (frame, since) = (next, .now) }
        }
        return frame
    }

    private func poster(_ title: String, in view: UIView) -> NativeTVLibraryCell? {
        if let cell = view as? NativeTVLibraryCell, cell.accessibilityLabel == title { return cell }
        return view.subviews.lazy.compactMap { self.poster(title, in: $0) }.first
    }

    private func sampleContainer(_ view: UIView, in window: UIWindow, expected: CGRect) async throws {
        let deadline = ContinuousClock.now + .milliseconds(700)
        var frames: [CGRect] = []
        while ContinuousClock.now < deadline {
            let layer = view.layer.presentation() ?? view.layer
            let windowLayer = window.layer.presentation() ?? window.layer
            frames.append(layer.convert(layer.bounds, to: windowLayer))
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertFalse(frames.isEmpty)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.minY).min()), expected.minY, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.minY).max()), expected.minY, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.height).min()), expected.height, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.height).max()), expected.height, accuracy: 0.5)
    }

    private func navigationController(in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController { return navigation }
        return controller.children.lazy.compactMap { self.navigationController(in: $0) }.first
    }

    private func searchBar(in view: UIView) -> UISearchBar? {
        if let search = view as? UISearchBar { return search }
        return view.subviews.lazy.compactMap { self.searchBar(in: $0) }.first
    }

    private func makeFixture(isPinned: Bool = true, hasBrowse: Bool = false, seerConnected: Bool = false) async throws -> Fixture {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let fixture = Fixture(scene: scene, isPinned: isPinned, hasBrowse: hasBrowse, seerConnected: seerConnected)
        do {
            if hasBrowse {
                try await waitFor { fixture.model.browseView?.window === fixture.window }
                return fixture
            }
            let layoutDeadline = ContinuousClock.now + .seconds(5)
            while (searchBar(in: fixture.window)?.bounds.isEmpty != false
                   || fixture.model.search.state.value == nil),
                  ContinuousClock.now < layoutDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let sections = try XCTUnwrap(fixture.model.search.state.value)
            XCTAssertEqual(SearchSection.results(in: sections, scope: .topResults).map(\.id), ["movie"])
            try await Task.sleep(for: .milliseconds(250))
            return fixture
        } catch {
            fixture.close()
            throw error
        }
    }

    @MainActor private final class Fixture {
        let model = Model()
        let window: UIWindow
        let previous: UIWindow?
        let host: UIHostingController<SearchRoot>

        init(scene: UIWindowScene, isPinned: Bool, hasBrowse: Bool, seerConnected: Bool) {
            model.seerConnected = seerConnected
            if hasBrowse { model.search.query = "" }
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
            host = UIHostingController(rootView: SearchRoot(model: model, isPinned: isPinned, hasBrowse: hasBrowse))
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
    }

    @MainActor @Observable
    final class Model {
        let profile = Profile(name: "Viewer")
        let chrome = NavigationChromeModel()
        var selection = NavigationRailDestination.search
        var path = NavigationPath()
        var submittedTerm: String?
        var seerConnected = false
        let search = SearchViewModel(
            accounts: [.init(account: .init(id: "fixture", from: SearchStudioFixture().session), provider: SearchStudioFixture())],
            debounceMilliseconds: 0,
            seerSearch: { query in
                let movie = MediaItem(id: "movie", title: "Movie", kind: .movie,
                                      allowsTitleBasedMetadataMatching: false,
                                      availability: query == "Mov" ? .pending : .unknown,
                                      locallyValidatedPlayableSource: false)
                guard query == "Alex Rivera" else { return .init(items: [movie]) }
                let person = MediaPerson(id: "tmdb:person:42", name: "Alex Rivera")
                return .init(items: [movie], people: [person], knownForIDs: [movie.id],
                             knownForByPerson: [person.id: [movie.id]])
            }
        )
        var selectedPerson: SearchPerson?
        @ObservationIgnored weak var detailView: UIView?
        @ObservationIgnored weak var browseView: UIView?

        init() { search.query = "Movie" }
    }

    private struct SearchRoot: View {
        @Bindable var model: Model
        let isPinned: Bool
        let hasBrowse: Bool

        var body: some View {
            if isPinned {
                NavigationRailShell(
                    profile: model.profile, entries: [],
                    destinations: [.home, .search, .settings],
                    selection: $model.selection, onOpenProfileSwitcher: {},
                    chrome: model.chrome, content: stack, contentDestination: .search
                )
            } else {
                stack.ignoresSafeArea()
            }
        }

        private var stack: some View {
            NavigationStack(path: $model.path) {
                SearchView(viewModel: model.search, isActive: model.path.isEmpty, hasBrowse: hasBrowse,
                           submittedTerm: $model.submittedTerm, onSelectPerson: { hit in
                               model.selectedPerson = hit
                               model.path.append(1)
                           }) { active in
                    BrowseProbe(model: model, active: active)
                } onSelect: { _ in model.path.append(1) }
                    .environment(\.plozzSeerConnected, model.seerConnected)
                    .modifier(NavigationRailSearchRootInset())
                    .navigationDestination(for: Int.self) { _ in
                        DetailProbe(model: model)
                            .ignoresSafeArea()
                            .toolbar(.hidden, for: .navigationBar)
                    }
            }
            .reportsNavigationDepth(model.path.count, to: isPinned ? model.chrome : nil)
        }
    }

    private struct BrowseProbe: UIViewRepresentable {
        let model: Model
        let active: Bool

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            model.browseView = view
            return view
        }

        func updateUIView(_ uiView: UIView, context: Context) { uiView.isUserInteractionEnabled = active }
    }

    private struct DetailProbe: UIViewRepresentable {
        let model: Model

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.backgroundColor = .blue
            model.detailView = view
            return view
        }

        func updateUIView(_ uiView: UIView, context: Context) {}
    }
}
