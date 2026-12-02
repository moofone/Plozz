import CoreGraphics

/// Which edges of the guide's timeline have more content hidden beyond them, and the one static mask that softens
/// those edges. The decision is two comparisons; the mask is rebuilt only when one of them flips.
struct PrototypeGuideEdgeFade: Equatable {
    /// More guide lies before (earlier than) the visible timeline: the leading edge softens.
    var before = false
    /// More guide lies after (later than) the visible timeline: the trailing edge softens.
    var after = false

    /// Half a point of slack so a settled animation's rounding never reads as "more" before the guide has paged.
    private static let tolerance: CGFloat = 0.5
    /// The last stop of the guide's data can land a few points short of the scroll limit (focus reveals a whole
    /// programme, not the limit). A sliver narrower than half the soft edge is not "more guide".
    private static let endSlack: CGFloat = rampWidth / 2

    init(before: Bool = false, after: Bool = false) {
        self.before = before
        self.after = after
    }

    /// `logicalOffset` is the leading-relative timeline offset; `maximumOffset` is how far it can go.
    /// A guide that fits its viewport has `maximumOffset == 0` and softens nothing.
    init(logicalOffset: CGFloat, maximumOffset: CGFloat) {
        before = logicalOffset > Self.tolerance
        after = logicalOffset < maximumOffset - Self.endSlack
    }

    var isActive: Bool { before || after }

    /// The ruler's mask strengths: only the leading edge (the first time label softens once the guide has paged);
    /// no ruler label reaches the trailing edge, so it never fades there.
    var rulerStrengths: (leading: CGFloat, trailing: CGFloat) { (before ? 1 : 0, 0) }

    /// The soft edge's width, matched by the ruler's own mask so the two line up.
    static let rampWidth: CGFloat = 48
    private static let samples = 12

    /// Mask alphas across one ramp, from the edge (index 0) inward: a smoothstep from `1 - strength` to opaque.
    /// A ramp that is not shown has strength 0, so every alpha is 1 and a flip only changes these numbers.
    static func rampAlphas(strength: CGFloat) -> [CGFloat] {
        (0...samples).map { step in
            let u = CGFloat(step) / CGFloat(samples)
            return 1 - strength * (1 - u * u * (3 - 2 * u))
        }
    }

    /// Where the mask's pieces sit, in physical (always left-to-right) points. The plates and the middle are solid;
    /// only the two ramps are gradients, each as wide as itself, so a ramp's edge stays sharp however wide the guide.
    struct Layout: Equatable {
        struct Ramp: Equatable {
            var frame: CGRect
            /// The faded edge is the ramp's left side (otherwise its right).
            var edgeOnLeft: Bool
        }
        var solids: [CGRect]
        var leading: Ramp
        var trailing: Ramp
        /// Nothing is drawn within this distance of the trailing physical edge (the timeline ends one cell gap short).
        var trailingInset: CGFloat = 0
    }

    static func layout(width: CGFloat, height: CGFloat, pinnedWidth: CGFloat, isRTL: Bool,
                       ramp: CGFloat = rampWidth, pixelScale: CGFloat = 1, trailingInset: CGFloat = 0) -> Layout {
        func snap(_ x: CGFloat) -> CGFloat { (x * pixelScale).rounded() / pixelScale }
        let pinned = snap(min(max(0, pinnedWidth), max(0, width)))
        let w = snap(max(0, width))
        let inset = min(snap(max(0, trailingInset)), max(0, w - pinned))
        let r = snap(min(ramp, max(0, width - pinned - inset) / 2))
        func box(_ x0: CGFloat, _ x1: CGFloat) -> CGRect { CGRect(x: x0, y: 0, width: max(0, x1 - x0), height: height) }
        if isRTL {
            let edge = w - pinned
            return Layout(
                solids: [box(inset + r, edge - r), box(edge, w)],
                leading: .init(frame: box(edge - r, edge), edgeOnLeft: false),
                trailing: .init(frame: box(inset, inset + r), edgeOnLeft: true),
                trailingInset: inset)
        }
        return Layout(
            solids: [box(0, pinned), box(pinned + r, w - inset - r)],
            leading: .init(frame: box(pinned, pinned + r), edgeOnLeft: true),
            trailing: .init(frame: box(w - inset - r, w - inset), edgeOnLeft: false),
            trailingInset: inset)
    }

    /// The part of a focused cell that must stay fully drawn: the focused cell is never faded. `focused` is the cell's
    /// frame in the container's coordinates; the result is its span clamped to what the timeline draws, at the cell's own
    /// height (other rows still fade), or nil when no shown ramp touches it.
    func exemption(for focused: CGRect?, in layout: Layout) -> CGRect? {
        guard let focused, !focused.isEmpty else { return nil }
        let shown = [(layout.leading, before), (layout.trailing, after)].filter { $0.1 }.map(\.0.frame)
        guard shown.contains(where: { $0.minX < focused.maxX && focused.minX < $0.maxX }) else { return nil }
        let lowest = min(layout.leading.frame.minX, layout.trailing.frame.minX)
        let highest = max(layout.leading.frame.maxX, layout.trailing.frame.maxX)
        let minX = max(focused.minX, lowest), maxX = min(focused.maxX, highest)
        guard maxX > minX else { return nil }
        return CGRect(x: minX, y: focused.minY, width: maxX - minX, height: focused.height)
    }

    /// Mask alpha at physical `x`, from the same pieces the layer tree draws. For tests.
    func alpha(at x: CGFloat, in layout: Layout, width: CGFloat? = nil, isRTL: Bool = false) -> CGFloat {
        if layout.trailingInset > 0, let width,
           isRTL ? x < layout.trailingInset : x >= width - layout.trailingInset { return 0 }
        if layout.solids.contains(where: { $0.minX <= x && x < $0.maxX }) { return 1 }
        for (piece, shown) in [(layout.leading, before), (layout.trailing, after)] where piece.frame.minX <= x && x < piece.frame.maxX {
            let alphas = Self.rampAlphas(strength: shown ? 1 : 0)
            let t = (x - piece.frame.minX) / max(piece.frame.width, 0.0001)
            let u = piece.edgeOnLeft ? t : 1 - t
            let position = u * CGFloat(alphas.count - 1)
            let low = min(alphas.count - 2, Int(position))
            return alphas[low] + (alphas[low + 1] - alphas[low]) * (position - CGFloat(low))
        }
        return 1
    }
}

#if os(tvOS)
import UIKit

/// A plain, non-scrolling parent of the guide's collection view. It carries the one static gradient mask: a mask on
/// the scroll view itself would scroll with its content. No blur, no per-row work, nothing per frame.
final class GuideEdgeFadeContainer: UIView {
    private let content: UIView
    private let maskRoot = CALayer()
    private let solids = [CALayer(), CALayer()]
    private let leadingRamp = CAGradientLayer()
    private let trailingRamp = CAGradientLayer()
    private(set) var fade = PrototypeGuideEdgeFade()
    private var pinnedWidth: CGFloat = 0
    private var isRTL = false
    private var trailingInset: CGFloat = 0
    private var laidOut: PrototypeGuideEdgeFade.Layout?
    /// The focused cell's frame in this view's coordinates, and the part of it a shown ramp would have faded.
    private var focusedFrame: CGRect?
    private var exempt: CGRect?
    private let exemptLayer: CALayer = {
        let layer = CALayer()
        layer.backgroundColor = UIColor.white.cgColor
        layer.edgeAntialiasingMask = []
        return layer
    }()

    init(content: UIView) {
        self.content = content
        super.init(frame: .zero)
        for piece in solids {
            piece.backgroundColor = UIColor.white.cgColor
            piece.edgeAntialiasingMask = []
            maskRoot.addSublayer(piece)
        }
        for ramp in [leadingRamp, trailingRamp] {
            ramp.startPoint = CGPoint(x: 0, y: 0.5)
            ramp.endPoint = CGPoint(x: 1, y: 0.5)
            ramp.edgeAntialiasingMask = []
            maskRoot.addSublayer(ramp)
        }
        maskRoot.addSublayer(exemptLayer)
        exemptLayer.isHidden = true
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The content tracks this view's size immediately (as when it was the controller's own view), not at the next layout
    // pass: callers that size the view and then scroll the collection in the same turn rely on it.
    override var frame: CGRect { didSet { syncContent() } }
    override var bounds: CGRect { didSet { syncContent() } }
    private func syncContent() { if content.frame != bounds { content.frame = bounds } }

    /// `trailingInset` (one cell gap while the guide can scroll, else 0) is where the drawn timeline ends short of the
    /// trailing edge. The one mask carries it, so every row ends at the same x whether or not a ramp is showing.
    /// Compare-and-set: nothing is written unless the flags, the plate width, the inset or the direction changed.
    ///
    /// `focused` (the focused cell's frame in this view's coordinates) is kept solid wherever a shown ramp would
    /// fade it: a focused cell is never faded. Only the clamped span that changes is written, so it costs nothing
    /// unless a focused cell sits under a ramp.
    func apply(_ newFade: PrototypeGuideEdgeFade, pinnedWidth: CGFloat, trailingInset: CGFloat = 0, isRTL: Bool,
               focused: CGRect? = nil, animated: Bool) {
        focusedFrame = focused
        let geometryStable = pinnedWidth == self.pinnedWidth && isRTL == self.isRTL && trailingInset == self.trailingInset
        if geometryStable, newFade == fade {
            // Only the focused cell may have moved. Nothing to do when no ramp is shown or it was and still is out of reach.
            guard newFade.isActive else { return }
            let next = newFade.exemption(for: focused, in: laidOut ?? currentLayout())
            guard next != exempt else { return }
            exempt = next
            writeExemption()
            return
        }
        let geometryChanged = pinnedWidth != self.pinnedWidth || isRTL != self.isRTL
            || trailingInset != self.trailingInset
        fade = newFade
        exempt = nil
        self.pinnedWidth = pinnedWidth
        self.trailingInset = trailingInset
        self.isRTL = isRTL
        refresh(animated: animated && !geometryChanged)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncContent()
        guard needsMask, maskRoot.frame != bounds else { return }
        refresh(animated: false)
    }

    private func currentLayout() -> PrototypeGuideEdgeFade.Layout {
        let scale = max(1, window?.screen.scale ?? traitCollection.displayScale)
        return PrototypeGuideEdgeFade.layout(
            width: bounds.width, height: bounds.height, pinnedWidth: pinnedWidth, isRTL: isRTL, pixelScale: scale,
            trailingInset: trailingInset)
    }

    private func writeExemption() {
        guard layer.mask === maskRoot else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let exempt {
            exemptLayer.frame = exempt
            exemptLayer.isHidden = false
        } else {
            exemptLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private var needsMask: Bool { fade.isActive || trailingInset > 0 }

    private func refresh(animated: Bool) {
        guard needsMask else {
            // Nothing to soften or cut (the guide fits): no mask, so no offscreen pass at all.
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let scale = max(1, window?.screen.scale ?? traitCollection.displayScale)
        let layout = PrototypeGuideEdgeFade.layout(
            width: bounds.width, height: bounds.height, pinnedWidth: pinnedWidth, isRTL: isRTL, pixelScale: scale,
            trailingInset: trailingInset)
        let attaching = layer.mask !== maskRoot
        CATransaction.begin()
        if animated && !attaching {
            CATransaction.setAnimationDuration(0.1)
        } else {
            CATransaction.setDisableActions(true)
        }
        if laidOut != layout || attaching {
            laidOut = layout
            maskRoot.frame = bounds
            for (piece, frame) in zip(solids, layout.solids) { piece.frame = frame }
            leadingRamp.frame = layout.leading.frame
            trailingRamp.frame = layout.trailing.frame
        }
        let leadingAlphas = PrototypeGuideEdgeFade.rampAlphas(strength: fade.before ? 1 : 0)
        let trailingAlphas = PrototypeGuideEdgeFade.rampAlphas(strength: fade.after ? 1 : 0)
        func colors(_ alphas: [CGFloat], edgeOnLeft: Bool) -> [CGColor] {
            (edgeOnLeft ? alphas : alphas.reversed()).map { UIColor(white: 1, alpha: $0).cgColor }
        }
        leadingRamp.colors = colors(leadingAlphas, edgeOnLeft: layout.leading.edgeOnLeft)
        trailingRamp.colors = colors(trailingAlphas, edgeOnLeft: layout.trailing.edgeOnLeft)
        if attaching { layer.mask = maskRoot }
        CATransaction.commit()
        exempt = fade.exemption(for: focusedFrame, in: layout)
        writeExemption()
    }
}
#endif
