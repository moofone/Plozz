#if os(tvOS)
import CoreModels
import SwiftUI
import UIKit
import XCTest
@testable import CoreUI

/// The leading captions are asked for by one page. Every other poster is drawn as before.
@MainActor
final class SearchCaptionStyleTests: XCTestCase {
    private let width: CGFloat = 275
    private let item = MediaItem(id: "1", title: "Heat", kind: .movie, productionYear: 1995)

    func testDefaultCellsKeepTheirSizeAndCentredCaptions() throws {
        let environment = EnvironmentValues()
        let metrics = environment.plozzMetrics
        let artwork = width - metrics.borderlessCardSideMargin * 2
        let title = UIFont.systemFont(ofSize: metrics.cardTitleFontSize, weight: .semibold)
        let subtitle = UIFont.systemFont(ofSize: metrics.cardSubtitleFontSize)
        XCTAssertEqual(
            NativeTVLibraryCell.height(for: width, environment: environment),
            artwork * 1.5 + PlozzTheme.Spacing.large + metrics.nativePosterCaptionSpacing
                + ceil(title.lineHeight) + 2 + ceil(subtitle.lineHeight)
                + metrics.nativePosterCaptionFocusTravel + metrics.posterCaptionInset
        )
        let caption = try caption(of: cell(environment))
        let label = try label(in: caption.title)
        XCTAssertEqual(label.font, title)
        XCTAssertEqual(shade(of: label), UIColor(environment.themePalette.secondaryText))
        XCTAssertEqual(label.frame.midX, caption.title.bounds.midX, accuracy: 0.5)
        XCTAssertEqual(caption.frame.minY, PlozzTheme.Spacing.large + artwork * 1.5 + metrics.nativePosterCaptionSpacing, accuracy: 0.5)
    }

    func testLeadingCaptionsStartAtThePostersEdgeAndBringRowsCloser() throws {
        let environment = EnvironmentValues()
        let metrics = environment.plozzMetrics
        let cell = cell(environment, captions: .leading)
        let caption = try caption(of: cell)
        let title = try label(in: caption.title)
        let subtitle = try label(in: caption.subtitle)
        XCTAssertEqual(caption.frame.minX, metrics.borderlessCardSideMargin)
        XCTAssertEqual(title.frame.minX, 0)
        XCTAssertEqual(subtitle.frame.minX, 0)
        XCTAssertEqual(title.font.pointSize, (metrics.cardSubtitleFontSize * 1.15).rounded())
        XCTAssertEqual(shade(of: title), UIColor(environment.themePalette.primaryText))
        XCTAssertEqual(shade(of: subtitle), UIColor(environment.themePalette.secondaryText))
        XCTAssertLessThan(
            NativeTVLibraryCell.height(for: width, environment: environment, captions: .leading),
            NativeTVLibraryCell.height(for: width, environment: environment)
        )

        var mirrored = environment
        mirrored.layoutDirection = .rightToLeft
        let right = try self.caption(of: self.cell(mirrored, captions: .leading))
        XCTAssertEqual(try label(in: right.title).frame.maxX, right.title.bounds.maxX, accuracy: 0.5)
    }

    func testHiddenCaptionsAndReuseStillWork() throws {
        var environment = EnvironmentValues()
        environment.plozzCardCaptionsHidden = true
        XCTAssertTrue(try caption(of: cell(environment, captions: .leading)).isHidden)

        let ordinary = EnvironmentValues()
        let reused = cell(ordinary, captions: .leading)
        configure(reused, ordinary, captions: .standard)
        let title = try caption(of: reused).title
        XCTAssertEqual(try label(in: title).frame.midX, title.bounds.midX, accuracy: 0.5)
        XCTAssertEqual(try label(in: title).font.pointSize, ordinary.plozzMetrics.cardTitleFontSize)
    }

    private func cell(_ environment: EnvironmentValues, captions: PosterCaptionStyle = .standard) -> NativeTVLibraryCell {
        let cell = NativeTVLibraryCell(frame: CGRect(
            x: 0, y: 0, width: width,
            height: NativeTVLibraryCell.height(for: width, environment: environment, captions: captions)
        ))
        configure(cell, environment, captions: captions)
        return cell
    }

    private func configure(_ cell: NativeTVLibraryCell, _ environment: EnvironmentValues, captions: PosterCaptionStyle) {
        cell.configure(item: item, spoilerSettings: .default, environment: environment, captions: captions)
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
    }

    private func caption(of cell: NativeTVLibraryCell) throws -> SystemPosterCaption.CaptionView {
        let caption = try XCTUnwrap(cell.subviews.compactMap { $0 as? SystemPosterCaption.CaptionView }.first)
        caption.layoutIfNeeded()
        for line in [caption.title, caption.subtitle] { line.layoutIfNeeded() }
        return caption
    }

    /// The color on screen: the text is drawn solid and its layer faded.
    private func shade(of label: UILabel) -> UIColor {
        label.textColor.withAlphaComponent(label.textColor.cgColor.alpha * (CGFloat(label.layer.opacity) * 100).rounded() / 100)
    }

    private func label(in line: NativePosterCaptionLine) throws -> UILabel {
        line.layoutIfNeeded()
        return try XCTUnwrap(line.subviews.compactMap { $0 as? UILabel }.first)
    }
}
#endif
