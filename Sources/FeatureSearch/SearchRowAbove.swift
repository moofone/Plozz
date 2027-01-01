#if os(tvOS)
import UIKit

/// The foot of the row above, dimmed, between the filters and the first whole row. As the results
/// move, one row's slice rolls out at the top and the next rolls in from below.
///
/// It shows the pictures the posters already have. A scroll step moves two views and draws nothing.
final class SearchRowAbove: UIView {
    static let dimmed: CGFloat = 0.65
    private static let gap: CGFloat = 6

    /// One row's slices, side by side.
    private final class Row: UIView {
        var number: Int?
        /// Every slice has its picture.
        var isComplete = false
        private var slices: [UIView] = []

        func show(_ pictures: [Slice]) {
            while slices.count < pictures.count {
                let slice = UIView()
                // On each slice: dimming them together would draw the row an extra time.
                slice.alpha = SearchRowAbove.dimmed
                slice.layer.cornerRadius = 12
                slice.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                slice.layer.masksToBounds = true
                addSubview(slice)
                slices.append(slice)
            }
            for (index, slice) in slices.enumerated() {
                let picture = index < pictures.count ? pictures[index] : nil
                slice.isHidden = picture?.image == nil
                guard let picture, let image = picture.image else {
                    slice.layer.contents = nil
                    continue
                }
                let frame = CGRect(x: picture.frame.minX, y: 0, width: picture.frame.width, height: bounds.height)
                if slice.frame != frame { slice.frame = frame }
                if slice.layer.contents as AnyObject? !== image { slice.layer.contents = image }
                let share = min(1, bounds.height / max(1, picture.frame.height))
                slice.layer.contentsRect = CGRect(x: 0, y: 1 - share, width: 1, height: share)
            }
        }
    }

    struct Slice {
        /// The whole picture's, in the results.
        let frame: CGRect
        let image: CGImage?
    }

    private let rows = [Row(), Row()]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        isHidden = true
        rows.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `row` is the first whole row and `progress` how far it has moved toward leaving, 0 to 1.
    /// `slices` is nil for a row whose posters aren't on screen.
    func show(before row: Int, progress: CGFloat, slices: (Int) -> [Slice]?) {
        let isEmpty = bounds.height < 8 || (row == 0 && progress <= 0)
        if isHidden != isEmpty { isHidden = isEmpty }
        guard !isEmpty else { return }
        let step = bounds.height + Self.gap
        for number in [row - 1, row] {
            let view = rows[number & 1]
            let isSized = view.bounds.size == bounds.size
            if !isSized { view.bounds.size = bounds.size }
            if view.number != number || !view.isComplete || !isSized {
                let pictures = number < 0 ? [] : slices(number)
                view.isComplete = pictures?.allSatisfy { $0.image != nil } == true
                // A row whose posters have gone keeps the slices it has.
                if pictures != nil || view.number != number || !isSized { view.show(pictures ?? []) }
                view.number = number
            }
            let top = CGFloat(number - row + 1) * step - progress * step
            let center = CGPoint(x: bounds.midX, y: top + bounds.height / 2)
            if view.center != center { view.center = center }
        }
    }

    /// Takes the pictures again next time, for artwork that has arrived since.
    func refresh() { for row in rows { row.isComplete = false } }
}
#endif
