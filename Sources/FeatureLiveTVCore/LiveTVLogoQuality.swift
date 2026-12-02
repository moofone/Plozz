import Foundation

/// A logo image's pixel size, or "vector" when it can be rendered at any size.
public enum LiveTVLogoSize: Equatable, Sendable {
    case vector
    case raster(width: Int, height: Int)
}

/// The size a logo is drawn at, in pixels at 4K (tvOS draws a 4K canvas at 2×).
public struct LiveTVLogoTarget: Equatable, Sendable {
    public let width: Int
    public let height: Int

    /// The guide row's logo box: 164 × 52 pt.
    public static let guide = LiveTVLogoTarget(width: 328, height: 104)
    /// The largest logo drawn, the channel panel's 351 × 124 pt box.
    public static let hero = LiveTVLogoTarget(width: 702, height: 248)
}

/// Where a logo candidate came from, in the order sources are preferred.
public enum LiveTVLogoSource: Int, Comparable, Sendable {
    case override, curated, tmdb, wikidata, xmltv, provider
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct LiveTVLogoCandidate: Equatable, Sendable {
    public let source: LiveTVLogoSource
    public let url: URL
    /// `nil` when the size is not known (an unmeasured raster).
    public let size: LiveTVLogoSize?

    public init(source: LiveTVLogoSource, url: URL, size: LiveTVLogoSize?) {
        self.source = source
        self.url = url
        self.size = size
    }
}

/// Quality-aware choice between logo candidates of the same channel.
public enum LiveTVLogoQuality {
    /// Is the image sharp when drawn uniformly scaled to fit the target? A vector always is; a raster is when it is at least as
    /// large as the box along the axis that limits it (never upscaled).
    public static func isCrisp(_ size: LiveTVLogoSize, for target: LiveTVLogoTarget) -> Bool {
        switch size {
        case .vector: true
        case .raster(let width, let height):
            width > 0 && height > 0 && (width >= target.width || height >= target.height)
        }
    }

    /// The pixel size to ask a renderer for: the target width for a vector, capped at Commons' 1,024; a raster is never asked for more
    /// than it has.
    public static func renditionWidth(for size: LiveTVLogoSize?, target: LiveTVLogoTarget) -> Int {
        let wanted = min(target.width, 1_024)
        if case .raster(let width, _)? = size { return min(wanted, width) }
        return wanted
    }

    /// 0 crisp, 1 unmeasured, 2 a measured raster below the target.
    private static func tier(_ candidate: LiveTVLogoCandidate, target: LiveTVLogoTarget) -> Int {
        guard let size = candidate.size else { return 1 }
        return isCrisp(size, for: target) ? 0 : 2
    }

    /// The candidate to draw. An override beats everything. Otherwise: a crisp candidate (source order breaks ties: curated, TMDB,
    /// Wikidata, XMLTV), then an unmeasured one, then the best measured raster below the target (the larger, then source order).
    /// The provider's own logo is last: it never beats a real logo of the same channel, even a soft one.
    public static func choose(_ candidates: [LiveTVLogoCandidate], target: LiveTVLogoTarget = .hero) -> LiveTVLogoCandidate? {
        if let override = candidates.first(where: { $0.source == .override }) { return override }
        let real = candidates.filter { $0.source != .provider }
        if let best = real.min(by: { lhs, rhs in
            let (left, right) = (tier(lhs, target: target), tier(rhs, target: target))
            if left != right { return left < right }
            if left == 2, area(lhs) != area(rhs) { return area(lhs) > area(rhs) }
            return lhs.source < rhs.source
        }) { return best }
        return candidates.first { $0.source == .provider }
    }

    private static func area(_ candidate: LiveTVLogoCandidate) -> Int {
        if case .raster(let width, let height)? = candidate.size { return width * height }
        return 0
    }
}

/// The best provider logo of a brand, for rows of one brand that carry different logos.
public enum LiveTVProviderLogoPicker {
    public struct Row: Equatable, Sendable {
        public let brand: String
        public let url: URL
        public let size: LiveTVLogoSize?
        public init(brand: String, url: URL, size: LiveTVLogoSize?) {
            self.brand = brand
            self.url = url
            self.size = size
        }
    }

    /// For each brand with at least one measured logo, the URL of its largest (a vector first). Brands with no measured logo are not
    /// in the answer, so each row keeps its own.
    public static func bestPerBrand(_ rows: [Row]) -> [String: URL] {
        var best: [String: Row] = [:]
        for row in rows where row.size != nil {
            guard let current = best[row.brand] else { best[row.brand] = row; continue }
            if score(row) > score(current) || (score(row) == score(current) && row.url.absoluteString < current.url.absoluteString) {
                best[row.brand] = row
            }
        }
        return best.mapValues(\.url)
    }

    private static func score(_ row: Row) -> Int {
        switch row.size {
        case .vector?: Int.max
        case .raster(let width, let height)?: width * height
        case nil: 0
        }
    }
}
