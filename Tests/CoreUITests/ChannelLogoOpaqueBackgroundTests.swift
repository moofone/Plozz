#if canImport(UIKit)
import Foundation
import XCTest
@testable import CoreUI

/// Real provider logos are 96×96 JPEGs with no alpha: the solid background must go
/// before the trim, and the result must stay a uniform scale of the trimmed ink.
final class ChannelLogoOpaqueBackgroundTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let directory = try XCTUnwrap(Bundle.module.url(
            forResource: "ChannelLogos", withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: directory.appendingPathComponent(name))
    }

    private func assertBackgroundRemoved(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try fixture(name)
        let source = try XCTUnwrap(ChannelLogoExtraction.decode(data), file: file, line: line)
        let sourcePixels = try XCTUnwrap(ChannelLogoExtraction.rgbaPixels(source), file: file, line: line)
        XCTAssertTrue(ChannelLogoExtraction.isOpaque(sourcePixels), "fixture must be opaque", file: file, line: line)

        let prepared = try XCTUnwrap(
            ChannelLogoExtraction.prepare(data: data, providerRequestsDarkBackground: false), file: file, line: line)
        let image = try XCTUnwrap(prepared.image.cgImage, file: file, line: line)
        let pixels = try XCTUnwrap(ChannelLogoExtraction.rgbaPixels(image), file: file, line: line)

        // Aspect comes from the returned image, i.e. the trimmed ink.
        XCTAssertEqual(prepared.aspect, Double(image.width) / Double(image.height), accuracy: 1e-9, file: file, line: line)
        // The background is gone: part of the frame is now see-through, and the ink stays.
        let total = pixels.width * pixels.height
        let clear = stride(from: 3, to: pixels.bytes.count, by: 4).filter { pixels.bytes[$0] <= 12 }.count
        let solid = stride(from: 3, to: pixels.bytes.count, by: 4).filter { pixels.bytes[$0] > 200 }.count
        XCTAssertGreaterThan(clear, 0, "background not removed", file: file, line: line)
        XCTAssertGreaterThan(solid, total / 20, "ink lost", file: file, line: line)
        // Trimming only ever removes pixels.
        XCTAssertLessThanOrEqual(image.width, source.width, file: file, line: line)
        XCTAssertLessThanOrEqual(image.height, source.height, file: file, line: line)
        // The trim touches ink on every side: no padding of the old background left.
        let trim = try XCTUnwrap(ChannelLogoExtraction.trimRect(pixels), file: file, line: line)
        XCTAssertEqual(trim, ChannelLogoPixelRect(x: 0, y: 0, width: pixels.width, height: pixels.height),
                       file: file, line: line)
    }

    func testCTVCalgaryJPEGLosesItsBackground() throws {
        try assertBackgroundRemoved("CA_EN__CTV_CALGARY.jpg")
    }

    func testCBCCalgaryJPEGLosesItsBackground() throws {
        try assertBackgroundRemoved("CA_EN__CBC_CALGARY_HD.jpg")
    }
}
#endif
