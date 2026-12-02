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

        /// The room the mockup reserves beside a logo for the 4K word: 2.5 font sizes.
        var badgeWidth: CGFloat { (badgeFontSize * Self.badgeWidthPerFontSize).rounded() }

        /// A badge's height (see `QualityBadge`).
        var badgeHeight: CGFloat { badgeFontSize * 1.34 }

        /// How far the badge rises above the logo's top edge, as a share of its own height (mockup `.pqc`: -22%).
        static let badgeRise: CGFloat = 0.22

        /// The width a badge draws at: its text, tracking and side padding (see `QualityBadge`).
        func badgeWidth(of text: String) -> CGFloat {
            let font = UIFont.systemFont(ofSize: badgeFontSize, weight: .bold)
            let textWidth = (text as NSString).size(withAttributes: [
                .font: font, .kern: badgeFontSize * 0.03
            ]).width
            return ceil(textWidth + badgeFontSize * 0.4)
        }

        /// Logo size for `aspect`; a badge beside the logo takes its width from the box.
        func logoSize(aspect: Double, hasBadge: Bool) -> CGSize {
            logoSize(aspect: aspect, reservingBadgeWidth: hasBadge ? badgeWidth : 0)
        }

        /// Where the logo and the badge sit in the box (origin at its top-left), as in the mockup: the logo is centred
        /// and scaled uniformly (a wide logo gives up the badge's room); the badge starts at the logo's trailing edge
        /// and rises 22% of its height above the logo's top, so it never covers the logo.
        func layout(aspect: Double, badge: String?) -> (logo: CGRect, badge: CGRect?) {
            let size = logoSize(aspect: aspect, reservingBadgeWidth: badge == nil ? 0 : badgeWidth)
            let logo = CGRect(
                x: (box.width - size.width) / 2, y: (box.height - size.height) / 2,
                width: size.width, height: size.height)
            guard let badge else { return (logo, nil) }
            return (logo, CGRect(
                x: logo.maxX, y: logo.minY - badgeHeight * Self.badgeRise,
                width: badgeWidth(of: badge), height: badgeHeight))
        }

        private func logoSize(aspect: Double, reservingBadgeWidth reserved: CGFloat) -> CGSize {
            let size = ChannelLogoExtraction.fittedSize(aspect: aspect, in: box)
            guard reserved > 0, size.width > 0 else { return size }
            let room = max(1, box.width - reserved)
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
        /// The trimmed content is under ``ChannelLogoExtraction/lowQualityLongSide`` pixels on its long side:
        /// too small to draw crisply, so any better logo should win over it.
        let isLowQuality: Bool
    }

    /// Trimmed provider logos whose longer side is below this many pixels are low quality.
    static let lowQualityLongSide = 48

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

    /// The share of see-through pixels below which an image still counts as a flattened,
    /// boxed logo: rounded corners and anti-aliased box edges are transparent in many PNGs.
    static let boxedTransparentFraction = 0.05

    /// True when almost no pixel is transparent: a logo drawn on a solid box, possibly with a
    /// few see-through corner or edge pixels, whose box must be removed before trimming.
    static func isMostlyOpaque(_ pixels: ChannelLogoPixels) -> Bool {
        let total = pixels.bytes.count / 4
        guard total > 0 else { return false }
        var transparent = 0
        var index = 3
        while index < pixels.bytes.count {
            if Int(pixels.bytes[index]) < opaqueAlphaThreshold { transparent += 1 }
            index += 4
        }
        return Double(transparent) / Double(total) <= boxedTransparentFraction
    }

    /// Decodes at natural size without colour management, removes a solid baked-in
    /// background from opaque images, then trims and classifies. Images larger than
    /// ``maximumPixelSize`` on a side are downsampled first. The aspect always comes
    /// from the image that is returned, so drawing it scaled uniformly cannot distort it.
    static func prepare(data: Data, providerRequestsDarkBackground: Bool) -> Prepared? {
        guard var cgImage = decode(data), var pixels = rgbaPixels(cgImage) else { return nil }
        if isMostlyOpaque(pixels),
           let stripped = UIImage(cgImage: cgImage).preparedAsHeroLogo()?.image.cgImage,
           let strippedPixels = rgbaPixels(stripped) {
            cgImage = stripped
            pixels = strippedPixels
        }
        // Logos that touch or are clipped by the image edge defeat the hero stripper's flat-border test:
        // a flat background that surrounds the logo is still a box and goes too.
        if isMostlyOpaque(pixels),
           let cleared = removingEdgeBackground(pixels), let clearedImage = makeImage(cleared) {
            cgImage = clearedImage
            pixels = cleared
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
            isDark: dark,
            isLowQuality: max(result.width, result.height) < lowQualityLongSide
        )
    }

    static let maximumPixelSize = 1_024

    /// Squared colour distance (0–255 per channel) from the background colour that is cleared outright.
    private static let backgroundClearDistanceSquared = 45 * 45
    /// Beyond this squared distance a pixel is fully logo; between the two the alpha is graded.
    private static let backgroundKeepDistanceSquared = 120 * 120
    /// Share of the image's edge pixels one colour must cover to count as the background.
    private static let backgroundEdgeShare = 0.4

    /// Clears a flat background that touches the image edge, reaching only pixels connected to the edge, so
    /// colour inside the logo (white letters in a blue outline) stays. The background colour is the dominant
    /// (quantised) colour of the edge pixels, which must cover ``backgroundEdgeShare`` of them. Returns `nil`
    /// when there is no such background or it would erase the logo.
    static func removingEdgeBackground(_ pixels: ChannelLogoPixels) -> ChannelLogoPixels? {
        let width = pixels.width, height = pixels.height
        guard width > 2, height > 2 else { return nil }
        let edge: [Int] = (0..<width).flatMap { [$0, (height - 1) * width + $0] }
            + (1..<(height - 1)).flatMap { [$0 * width, $0 * width + width - 1] }
        var bins: [Int: (count: Int, r: Int, g: Int, b: Int)] = [:]
        for index in edge {
            let o = index * 4
            let key = Int(pixels.bytes[o] >> 4) << 8 | Int(pixels.bytes[o + 1] >> 4) << 4 | Int(pixels.bytes[o + 2] >> 4)
            var bin = bins[key] ?? (0, 0, 0, 0)
            bin.count += 1
            bin.r += Int(pixels.bytes[o]); bin.g += Int(pixels.bytes[o + 1]); bin.b += Int(pixels.bytes[o + 2])
            bins[key] = bin
        }
        guard let best = bins.values.max(by: { $0.count < $1.count }),
              Double(best.count) >= backgroundEdgeShare * Double(edge.count) else { return nil }
        let bg = (r: best.r / best.count, g: best.g / best.count, b: best.b / best.count)
        func distance(_ index: Int) -> Int {
            let o = index * 4
            let dr = Int(pixels.bytes[o]) - bg.r, dg = Int(pixels.bytes[o + 1]) - bg.g, db = Int(pixels.bytes[o + 2]) - bg.b
            return dr * dr + dg * dg + db * db
        }
        var cleared = [Bool](repeating: false, count: width * height)
        var stack: [Int] = []
        for index in edge where distance(index) <= backgroundClearDistanceSquared && !cleared[index] {
            cleared[index] = true
            stack.append(index)
        }
        while let index = stack.popLast() {
            let x = index % width, y = index / width
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
            where nx >= 0 && ny >= 0 && nx < width && ny < height {
                let next = ny * width + nx
                if !cleared[next], distance(next) <= backgroundClearDistanceSquared {
                    cleared[next] = true
                    stack.append(next)
                }
            }
        }
        var bytes = pixels.bytes
        var removed = 0
        for index in 0..<(width * height) {
            let o = index * 4
            if cleared[index] {
                bytes[o] = 0; bytes[o + 1] = 0; bytes[o + 2] = 0; bytes[o + 3] = 0
                removed += 1
                continue
            }
            // Anti-aliased rim: a pixel touching the cleared region fades in with its distance from the background.
            let x = index % width, y = index / width
            let touches = [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)].contains { nx, ny in
                nx >= 0 && ny >= 0 && nx < width && ny < height && cleared[ny * width + nx]
            }
            let d = distance(index)
            if touches, d < backgroundKeepDistanceSquared {
                let t = Double(d - backgroundClearDistanceSquared)
                    / Double(backgroundKeepDistanceSquared - backgroundClearDistanceSquared)
                bytes[o + 3] = UInt8(max(0, min(255, (t * 255).rounded())))
            }
        }
        // Nothing to do, or the "background" was the logo.
        guard removed > 0, removed * 20 < width * height * 19 else { return nil }
        return ChannelLogoPixels(width: width, height: height, bytes: bytes)
    }

    /// A CGImage from straight-alpha pixels.
    static func makeImage(_ pixels: ChannelLogoPixels) -> CGImage? {
        var premultiplied = pixels.bytes
        var index = 0
        while index < premultiplied.count {
            let alpha = Int(premultiplied[index + 3])
            if alpha < 255 {
                for channel in 0..<3 {
                    premultiplied[index + channel] = UInt8((Int(premultiplied[index + channel]) * alpha + 127) / 255)
                }
            }
            index += 4
        }
        return premultiplied.withUnsafeMutableBytes { raw -> CGImage? in
            CGContext(
                data: raw.baseAddress, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                bytesPerRow: pixels.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        }
    }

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
                guard let (data, response) = try? await ArtworkSession.data(from: url) else { return nil }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return nil }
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
