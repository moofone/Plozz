#if canImport(UIKit)
import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// Decoded RGBA pixels with straight (non-premultiplied) alpha, row-major, four bytes per pixel.
struct ChannelLogoPixels: Equatable {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(width: Int, height: Int, bytes: [UInt8]) {
        guard width > 0, height > 0, bytes.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.bytes = bytes
    }
}

struct ChannelLogoPixelRect: Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

/// Colour channel logo treatment for the Live TV guide: trim, dark-logo test and fit.
///
/// Works only on the logo the provider supplied. The functions are pure so the
/// treatment can be checked against reference buffers without a view.
enum ChannelLogoExtraction {
    /// Pixels at or below this alpha (0–255) are treated as empty when trimming.
    static let trimAlphaThreshold = 12
    /// Only pixels above this alpha (0–255) take part in the dark-logo test.
    static let darkAlphaThreshold = 128
    /// Mean luminance (0–1) below which a logo is drawn as a white silhouette.
    static let darkLuminanceThreshold = 0.28
    /// Every Nth pixel of the buffer is sampled for the dark-logo test.
    static let darkSamplePixelStride = 4
    /// Share of the logo box area that the fitted logo aims to cover.
    static let areaFill = 0.42

    /// Bounding box of pixels whose alpha exceeds ``trimAlphaThreshold``; `nil` when none do.
    static func trimRect(_ pixels: ChannelLogoPixels) -> ChannelLogoPixelRect? {
        var minX = pixels.width, minY = pixels.height, maxX = -1, maxY = -1
        pixels.bytes.withUnsafeBufferPointer { bytes in
            for y in 0..<pixels.height {
                let row = y * pixels.width
                for x in 0..<pixels.width where Int(bytes[(row + x) * 4 + 3]) > trimAlphaThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    maxY = y
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return ChannelLogoPixelRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Mean Rec. 709 luminance (0–255) of sampled, mostly opaque pixels of the untrimmed image;
    /// `nil` when no sampled pixel qualifies.
    static func meanLuminance(_ pixels: ChannelLogoPixels) -> Double? {
        var sum = 0.0
        var count = 0
        pixels.bytes.withUnsafeBufferPointer { bytes in
            var index = 0
            let step = darkSamplePixelStride * 4
            while index + 3 < bytes.count {
                if Int(bytes[index + 3]) > darkAlphaThreshold {
                    sum += 0.2126 * Double(bytes[index]) + 0.7152 * Double(bytes[index + 1])
                        + 0.0722 * Double(bytes[index + 2])
                    count += 1
                }
                index += step
            }
        }
        return count > 0 ? sum / Double(count) : nil
    }

    static func isDark(_ pixels: ChannelLogoPixels, providerRequestsDarkBackground: Bool) -> Bool {
        if providerRequestsDarkBackground { return true }
        guard let mean = meanLuminance(pixels) else { return false }
        return mean / 255 < darkLuminanceThreshold
    }

    /// Equal-area fit: wide and square logos cover the same share of `box`,
    /// then the result is clamped inside it.
    static func fittedSize(aspect: Double, in box: CGSize, areaFill: Double = areaFill) -> CGSize {
        guard aspect > 0, aspect.isFinite, box.width > 0, box.height > 0 else { return .zero }
        let height = (areaFill * Double(box.width) * Double(box.height) / aspect).squareRoot()
        let width = height * aspect
        let scale = min(1, Double(box.width) / width, Double(box.height) / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    /// Guide-row geometry in points, derived from the 1080p reference row
    /// (252 × 82 plate, 164 × 52 logo box, 18.5 badge font) scaled to the actual cell.
    struct GuideGeometry: Equatable {
        static let referenceCellSize = CGSize(width: 252, height: 82)
        static let referenceBoxSize = CGSize(width: 164, height: 52)
        static let referenceBadgeFontSize: CGFloat = 18.5
        static let badgeWidthPerFontSize: CGFloat = 2.5

        let box: CGSize
        let badgeFontSize: CGFloat

        init(cellSize: CGSize) {
            let widthScale = cellSize.width / Self.referenceCellSize.width
            let heightScale = cellSize.height / Self.referenceCellSize.height
            box = CGSize(
                width: max(1, Self.referenceBoxSize.width * widthScale),
                height: max(1, Self.referenceBoxSize.height * heightScale)
            )
            badgeFontSize = Self.referenceBadgeFontSize * min(widthScale, heightScale)
        }

        var badgeWidth: CGFloat { (badgeFontSize * Self.badgeWidthPerFontSize).rounded() }

        /// Logo size for `aspect`; a badge beside the logo's corner takes its width from the box.
        func logoSize(aspect: Double, hasBadge: Bool) -> CGSize {
            let size = ChannelLogoExtraction.fittedSize(aspect: aspect, in: box)
            guard hasBadge, size.width > 0 else { return size }
            let room = max(1, box.width - badgeWidth)
            let scale = min(1, room / size.width)
            return CGSize(width: size.width * scale, height: size.height * scale)
        }
    }

    /// A logo prepared for the bare guide treatment.
    struct Prepared: @unchecked Sendable {
        /// The trimmed provider image in its own colours.
        let image: UIImage
        let aspect: Double
        let isDark: Bool
    }

    /// Alpha (0–255) below which a pixel counts as see-through when deciding whether a logo is opaque.
    static let opaqueAlphaThreshold = 250

    /// True when no pixel is meaningfully transparent: JPEGs and flattened PNGs, whose
    /// background is part of the picture and has to be removed before trimming.
    static func isOpaque(_ pixels: ChannelLogoPixels) -> Bool {
        var index = 3
        while index < pixels.bytes.count {
            if Int(pixels.bytes[index]) < opaqueAlphaThreshold { return false }
            index += 4
        }
        return true
    }

    /// Decodes at natural size without colour management, removes a solid baked-in
    /// background from opaque images, then trims and classifies. Images larger than
    /// ``maximumPixelSize`` on a side are downsampled first. The aspect always comes
    /// from the image that is returned, so drawing it scaled uniformly cannot distort it.
    static func prepare(data: Data, providerRequestsDarkBackground: Bool) -> Prepared? {
        guard var cgImage = decode(data), var pixels = rgbaPixels(cgImage) else { return nil }
        if isOpaque(pixels),
           let stripped = UIImage(cgImage: cgImage).preparedAsHeroLogo()?.image.cgImage,
           let strippedPixels = rgbaPixels(stripped) {
            cgImage = stripped
            pixels = strippedPixels
        }
        let dark = isDark(pixels, providerRequestsDarkBackground: providerRequestsDarkBackground)
        var result = cgImage
        if let trim = trimRect(pixels),
           let cropped = cgImage.cropping(to: CGRect(x: trim.x, y: trim.y, width: trim.width, height: trim.height)) {
            result = cropped
        }
        return Prepared(
            image: UIImage(cgImage: result),
            aspect: Double(result.width) / Double(result.height),
            isDark: dark
        )
    }

    static let maximumPixelSize = 1_024

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longestSide = max(
            (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0,
            (properties?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        )
        if longestSide > maximumPixelSize {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// Raw device-RGB pixels (no colour conversion), un-premultiplied.
    static func rgbaPixels(_ image: CGImage) -> ChannelLogoPixels? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var index = 0
        while index < bytes.count {
            let alpha = Int(bytes[index + 3])
            if alpha > 0, alpha < 255 {
                for channel in 0..<3 {
                    bytes[index + channel] = UInt8(min(255, (Int(bytes[index + channel]) * 255 + alpha / 2) / alpha))
                }
            }
            index += 4
        }
        return ChannelLogoPixels(width: width, height: height, bytes: bytes)
    }
}

/// Loads provider logo bytes through the shared artwork session, prepares them off the
/// main thread, and remembers the result per URL and dark-background flag.
actor ChannelLogoExtractionLoader {
    static let shared = ChannelLogoExtractionLoader()

    private struct Key: Hashable {
        let url: URL
        let providerRequestsDarkBackground: Bool
    }

    private final class Entry {
        let prepared: ChannelLogoExtraction.Prepared
        init(_ prepared: ChannelLogoExtraction.Prepared) { self.prepared = prepared }
    }

    private static let memo: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 400
        return cache
    }()

    private var inFlight: [Key: Task<ChannelLogoExtraction.Prepared?, Never>] = [:]

    private static func memoKey(_ url: URL, _ dark: Bool) -> NSString {
        "\(dark ? 1 : 0)|\(url.absoluteString)" as NSString
    }

    /// Synchronous lookup so a recycled row does not flash empty.
    nonisolated static func cached(url: URL, providerRequestsDarkBackground: Bool) -> ChannelLogoExtraction.Prepared? {
        memo.object(forKey: memoKey(url, providerRequestsDarkBackground))?.prepared
    }

    func prepared(url: URL, providerRequestsDarkBackground: Bool) async -> ChannelLogoExtraction.Prepared? {
        if let hit = Self.cached(url: url, providerRequestsDarkBackground: providerRequestsDarkBackground) {
            return hit
        }
        let key = Key(url: url, providerRequestsDarkBackground: providerRequestsDarkBackground)
        let task: Task<ChannelLogoExtraction.Prepared?, Never>
        if let running = inFlight[key] {
            task = running
        } else {
            task = Task.detached(priority: .userInitiated) {
                // Logos are kept permanently, so each is downloaded once.
                guard let data = await LiveTVLogoImageStore.shared.data(for: url) else { return nil }
                return ChannelLogoExtraction.prepare(
                    data: data, providerRequestsDarkBackground: providerRequestsDarkBackground
                )
            }
            inFlight[key] = task
        }
        let result = await task.value
        inFlight[key] = nil
        if let result {
            Self.memo.setObject(Entry(result), forKey: Self.memoKey(url, providerRequestsDarkBackground))
        }
        return result
    }
}
#endif
