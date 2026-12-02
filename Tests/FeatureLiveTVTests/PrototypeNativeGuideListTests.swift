#if DEBUG && os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV

@MainActor
final class PrototypeNativeGuideListTests: XCTestCase {
    private typealias Guide = PrototypeNativeGuideList<Int, Text>

    func testLayoutIncludesSectionHeadersAndOnlyReturnsIntersectingRows() throws {
        let layout = PrototypeGuideCollectionLayout()
        let collection = UICollectionView(
            frame: CGRect(x: 0, y: 0, width: 1_400, height: 720), collectionViewLayout: layout)
        layout.update(rowCount: 100_000, rowHeight: 144, sectionHeight: 68, sectionStarts: [2, 5])
        let expectedHeights: [CGFloat] = [144, 144, 212, 144, 144, 212, 144]
        var y = PrototypeLayout.smallGap
        for (index, height) in expectedHeights.enumerated() {
            let attributes = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)))
            XCTAssertEqual(attributes.frame, CGRect(x: 0, y: y, width: 1_400, height: height))
            XCTAssertEqual(
                layout.layoutAttributesForElements(in: attributes.frame)?.map(\.indexPath.item), [index])
            y += height
        }
        let target = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 99_900, section: 0)))
        let visible = try XCTUnwrap(layout.layoutAttributesForElements(in: CGRect(
            x: 0, y: target.frame.minY, width: 1_400, height: 720)))
        XCTAssertEqual(visible.map(\.indexPath.item), Array(99_900..<99_905))
        XCTAssertEqual(layout.collectionViewContentSize.height, PrototypeLayout.smallGap + 100_000 * 144 + 2 * 68)
        XCTAssertEqual(layout.collectionViewContentSize.width, collection.bounds.width)
        XCTAssertNil(layout.layoutAttributesForItem(at: IndexPath(item: 100_000, section: 0)))
        XCTAssertTrue(try XCTUnwrap(layout.layoutAttributesForElements(in: CGRect(x: 0, y: -100, width: 100, height: 10))).isEmpty)
    }

    func testLayoutAdaptsToScaledHeightsWidthAndCatalogRemoval() throws {
        let layout = PrototypeGuideCollectionLayout()
        let collection = UICollectionView(
            frame: CGRect(x: 0, y: 0, width: 1_400, height: 720), collectionViewLayout: layout)
        layout.update(rowCount: 30, rowHeight: 288, sectionHeight: 100, sectionStarts: [2, 5])
        let section = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 5, section: 0)))
        XCTAssertEqual(section.frame.height, 388)
        XCTAssertEqual(section.frame.minY, PrototypeLayout.smallGap + 5 * 288 + 100)
        XCTAssertTrue(layout.shouldInvalidateLayout(forBoundsChange: CGRect(x: 0, y: 0, width: 600, height: 720)))
        XCTAssertFalse(layout.shouldInvalidateLayout(forBoundsChange: collection.bounds.offsetBy(dx: 0, dy: 288)))
        collection.bounds.size.width = 600
        XCTAssertEqual(layout.layoutAttributesForItem(at: section.indexPath)?.frame.width, 600)
        layout.update(rowCount: 0, rowHeight: 288, sectionHeight: 100, sectionStarts: [])
        XCTAssertNil(layout.layoutAttributesForItem(at: section.indexPath))
        XCTAssertTrue(try XCTUnwrap(layout.layoutAttributesForElements(in: collection.bounds)).isEmpty)
        XCTAssertEqual(layout.collectionViewContentSize.height, PrototypeLayout.smallGap)
    }

    func testColdRestorationIntoHundredThousandRowsRemainsBounded() {
        let rows = (0..<100_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = PrototypeGuideScrollController()
        var renders = 0
        let list = Guide(
            rows: rows, scrollController: scroll, scrolled: { _, _ in }, revision: { _ in 0 }
        ) { row in
            renders += 1
            return Text(row.channelID)
        }
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list, environment: EnvironmentValues())
        let started = ContinuousClock.now
        scroll.scrollTo(rows[99_900], anchor: .center)
        controller.view.layoutIfNeeded()
        let elapsed = started.duration(to: .now)
        print("Guide cold restoration: rows=100000 elapsed=\(elapsed) rendered=\(renders)")
        XCTAssertLessThan(elapsed, .milliseconds(500), "Restoration must not synchronously lay out the entire catalog")
        XCTAssertLessThan(renders, 100)
        XCTAssertTrue(controller.collectionView.indexPathsForVisibleItems.contains { $0.item == 99_900 })
        for (index, anchor) in [(0, UnitPoint.top), (99_999, .center), (50_000, .top)] {
            scroll.scrollTo(rows[index], anchor: anchor)
            controller.view.layoutIfNeeded()
            XCTAssertTrue(controller.collectionView.indexPathsForVisibleItems.contains { $0.item == index })
        }
    }

    func testThousandsOfChannelsOnlyCreateVisibleRowHostsAndReuseUnchangedContent() {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = PrototypeGuideScrollController()
        var renders = 0
        let list = Guide(
            rows: rows, scrollController: scroll, scrolled: { _, _ in }, revision: { _ in 0 }
        ) { row in
            renders += 1
            return Text(row.channelID)
        }
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let rendered = renders
        XCTAssertGreaterThan(rendered, 0)
        XCTAssertLessThan(rendered, 100, "Offscreen channels must not materialize a full-catalog focus tree")
        XCTAssertLessThan(controller.children.count, 100)

        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        XCTAssertEqual(renders, rendered, "Unchanged row revisions must reuse their hosted content")

        scroll.scrollTo(rows[4_900], anchor: .top)
        controller.view.layoutIfNeeded()
        XCTAssertLessThan(renders, 200)
        XCTAssertLessThan(controller.children.count, 100, "Offscreen hosts must leave the controller hierarchy")
    }

    func testScrollMotionEasesOutOnceAndLandsExactlyOnTarget() {
        var motion = PrototypeGuideScrollMotion(start: 147, target: 235)
        var offsets: [CGFloat] = []
        while !motion.isFinished {
            motion.advance(by: 1.0 / 60, frameDuration: 1.0 / 60)
            offsets.append(motion.offset)
        }
        XCTAssertEqual(offsets.count, 18, "A move lasts \(PrototypeGuideScrollMotion.duration)s at 60Hz")
        XCTAssertEqual(offsets.last, 235)
        let steps = zip([147] + offsets, offsets).map { $1 - $0 }
        XCTAssertTrue(steps.allSatisfy { $0 > 0 }, "The guide moves one way every frame: \(steps)")
        XCTAssertEqual(steps, steps.sorted(by: >), "Each frame moves less than the one before: \(steps)")
        XCTAssertGreaterThan(steps[0], 88 * 0.1, "The move starts at speed")
    }

    func testScrollMotionContinuesAfterALateFrameInsteadOfJumping() {
        var motion = PrototypeGuideScrollMotion(start: 0, target: 100)
        motion.advance(by: 0.1, frameDuration: 1.0 / 60)
        XCTAssertEqual(motion.elapsed, 1.5 / 60, accuracy: 1e-9)
        var fast = PrototypeGuideScrollMotion(start: 0, target: 100)
        fast.advance(by: 1.0 / 120, frameDuration: 1.0 / 120)
        XCTAssertEqual(fast.elapsed, 1.0 / 120, accuracy: 1e-9, "Faster displays advance by their own refresh")
        let reversed = PrototypeGuideScrollMotion(start: 100, target: 12, duration: 0)
        XCTAssertTrue(reversed.isFinished)
        XCTAssertEqual(reversed.offset, 12)
    }

    func testFocusScrollReplacesTheSystemSettleWithOneDisplaySyncedMove() throws {
        let rows = (0..<200).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = PrototypeGuideScrollController()
        let list = Guide(
            rows: rows, scrollController: scroll, scrolled: { _, _ in }, revision: { _ in 0 }
        ) { row in Text(row.channelID) }
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let collection = controller.collectionView!
        let start = collection.contentOffset.y

        var target = CGPoint(x: 0, y: start + 88)
        controller.scrollViewWillEndDragging(collection, withVelocity: CGPoint(x: 0, y: 0.55), targetContentOffset: &target)
        XCTAssertEqual(target.y, start, "The system's own settle is cancelled")
        XCTAssertTrue(controller.focusScroller.isAnimating)
        var offsets: [CGFloat] = []
        let deadline = Date().addingTimeInterval(2)
        while controller.focusScroller.isAnimating, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            if offsets.last != collection.contentOffset.y { offsets.append(collection.contentOffset.y) }
        }
        XCTAssertFalse(controller.focusScroller.isAnimating)
        XCTAssertEqual(collection.contentOffset.y, start + 88)
        XCTAssertEqual(offsets, offsets.sorted(), "One move, never back: \(offsets)")
        XCTAssertGreaterThan(offsets.count, 4, "The move is animated frame by frame: \(offsets)")

        // A programmatic scroll takes over from a move under way.
        target = CGPoint(x: 0, y: start + 176)
        controller.scrollViewWillEndDragging(collection, withVelocity: CGPoint(x: 0, y: 0.55), targetContentOffset: &target)
        scroll.scrollTo(rows[0], anchor: .top)
        XCTAssertFalse(controller.focusScroller.isAnimating)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(collection.indexPathsForVisibleItems.contains { $0.item == 0 })
    }

    func testPresentationEnvironmentIgnoresPrivateFocusChangesButTracksVisiblePreferences() {
        var environment = EnvironmentValues()
        let baseline = Guide.RowEnvironment(environment)
        XCTAssertEqual(baseline, Guide.RowEnvironment(environment))
        environment.isEnabled = false
        XCTAssertNotEqual(baseline, Guide.RowEnvironment(environment))
        environment.isEnabled = true
        environment.layoutDirection = .rightToLeft
        XCTAssertNotEqual(baseline, Guide.RowEnvironment(environment))
        environment.layoutDirection = .leftToRight
        environment.plozzCardFocusStyle = .outlined
        XCTAssertNotEqual(baseline, Guide.RowEnvironment(environment))
    }
}
#endif
