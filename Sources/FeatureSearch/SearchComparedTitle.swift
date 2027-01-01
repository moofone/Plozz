#if os(tvOS)
import CoreModels
import CoreUI
import FeatureSearchCore
import Observation
import SwiftUI
import UIKit

/// The title that results are compared to, in words at the foot of the screen's left side. One
/// focus stop for the whole column, so Left reaches it from any row.
struct SearchComparedTitle: View {
    static let pictureWidth: CGFloat = 520
    static let wordsWidth: CGFloat = 327
    /// Where the results start, past the words and the gap after them.
    static let resultsInset = wordsWidth + 60

    let title: MediaSearchFilters.Title
    /// Its details, when they have arrived.
    let item: MediaItem?
    /// How many seasons a show has, when its episodes are the results.
    var seasons: Int?
    let region: SearchFocusHandoff
    let onFocusChange: (Bool) -> Void
    let change: () -> Void
    let open: (MediaItem) -> Void
    @FocusState private var isFocused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        Button(action: change) {
            words
                .frame(width: Self.wordsWidth, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .background { SearchFocusRegion(handoff: region) }
                .contentShape(Rectangle())
        }
        .buttonStyle(SearchBareStyle())
        .focusEffectDisabled()
        .focused($isFocused)
        .onChange(of: isFocused) { _, isFocused in onFocusChange(isFocused) }
        .onDisappear { onFocusChange(false) }
        .mediaItemContextMenu(
            for: item ?? MediaItem(id: "tmdb:\(title.tmdbID)", title: title.name, kind: title.kind), hasDetails: item != nil
        )
        .mediaItemNavigator(open)
        .accessibilityLabel(Text(verbatim: [title.name, year].compactMap(\.self).joined(separator: ", ")))
        .accessibilityHint(Text(action))
        .accessibilityIdentifier("search-compared-title")
        .padding(.bottom, 70)
        .ignoresSafeArea(edges: .bottom)
    }

    private var words: some View {
        let name = Text(verbatim: title.name)
        // As much as row headings follow the density, and the line under it as much as captions.
        let scale = metrics.sectionHeaderFontSize / PlozzMetrics.standard.sectionHeaderFontSize
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                name.font(.system(size: (46 * scale).rounded(), weight: .bold)).lineLimit(1).fixedSize()
                name.font(.system(size: (36 * scale).rounded(), weight: .bold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(palette.primaryText)
            .shadow(color: .black.opacity(palette.isLight ? 0 : 0.6), radius: 6, y: 1)
            // The same height either way, so the title stays where it is.
            Group {
                if isFocused {
                    Text(action)
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(SearchGlass.focusedInk)
                        .padding(.horizontal, 28)
                        .frame(height: 58)
                        .background {
                            Capsule(style: .continuous).fill(SearchGlass.focusedFill)
                                .shadow(color: .black.opacity(0.5), radius: 16, y: 10)
                        }
                } else {
                    Text(verbatim: details)
                        .font(.system(size: PosterCaptionStyle.leadingTitleSize(metrics)))
                        .foregroundStyle(palette.primaryText.opacity(0.78))
                        .lineLimit(1)
                        .shadow(color: .black.opacity(palette.isLight ? 0 : 0.6), radius: 6, y: 1)
                }
            }
            .frame(height: 58)
        }
    }

    private var action: LocalizedStringResource {
        title.kind == .series ? "Change Show" : "Change Movie"
    }

    private var year: String? { // l10n:content — a year
        (item?.productionYear ?? title.year).map { String($0) }
    }

    /// Year, length and stars, as the rating filter counts them, leaving out what isn't known.
    private var details: String { // l10n:content — numbers and symbols
        let scores = item?.ratings.filter { $0.scale == .outOfTen } ?? []
        let score = (scores.first { $0.source == .tmdb } ?? scores.first).map {
            "★ " + MediaSearchFilters.stars(forScore: $0.value).formatted(.number.locale(locale))
        }
        let length = seasons.map { count in
            var text = LocalizedStringResource("^[\(count) season](inflect: true)")
            text.locale = locale
            return String(AttributedString(localized: text).characters) // l10n:content — joined with numbers and symbols, in the view's locale
        } ?? item?.runtime?.runtimeBadgeText
        return [year, length, score].compactMap(\.self).joined(separator: " · ")
    }
}

/// The compared title's picture. Kept by the search screen, so a trip to the picker and back
/// doesn't load it again, and chosen once, so it never changes while shown.
@MainActor @Observable
final class SearchScene {
    private(set) var title: MediaSearchFilters.Title?
    private(set) var image: UIImage?
    @ObservationIgnored private var isSettled = false

    func load(_ title: MediaSearchFilters.Title, item: MediaItem?, artwork: ArtworkPresentationPolicy) async {
        if self.title != title { (self.title, image, isSettled) = (title, nil, false) }
        guard !isSettled, let item else { return }
        let picture = await Self.picture(for: item, artwork: artwork)
        guard !Task.isCancelled, self.title == title else { return }
        (image, isSettled) = (picture, true)
    }

    /// A scene from the title; without one, its poster art.
    private static func picture(for item: MediaItem, artwork: ArtworkPresentationPolicy) async -> UIImage? {
        let keepsLibraryArt = artwork.settings.preference(in: artwork.area) == .library
        // Art without lettering leads, as on other screens.
        var textless: URL?
        if !keepsLibraryArt {
            // A lookup that can't finish must not hold the picture back.
            textless = await withTaskGroup(of: URL?.self) { group in
                group.addTask {
                    async let poster = MediaArtworkSource.textlessPoster(insteadOfBackdropFor: item)
                    await TextlessBackdropStore.shared.prepare(for: item, variant: .heroBackdrop)
                    // The store's backdrop can still be lettered, when no other exists.
                    return await poster
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(3))
                    return nil
                }
                let poster = await group.next() ?? nil
                group.cancelAll()
                return poster
            } ?? TextlessBackdropStore.shared.backdrop(for: item)
        }
        return await SearchComparedPicture.first(
            for: item, textless: textless,
            keepsLibraryArt: keepsLibraryArt,
            posterArt: {
                guard let lookUp = MediaArtworkSource.heroFallback(
                    for: item, placement: .homeHero, prefersPortrait: true, language: artwork.artworkLanguage
                ) else { return nil }
                return await ArtworkSession.resolveArtwork(background: false, lookUp)
            },
            load: { url in
                Task.isCancelled ? nil : await ArtworkImageCache.shared.image(for: url, variant: .heroBackdrop)
            }
        )
    }
}

/// The picture behind the words, from the screen's left edge and the line under the keyboard
/// to its foot. It also steers focus between the title and the results.
struct SearchScenePicture: UIViewRepresentable {
    let image: UIImage?
    /// Marks something in the results, whose scroll view this follows as the keyboard does.
    let results: SearchFocusHandoff
    let titleHasFocus: Bool
    /// Focus moved into the results, or back up to the keyboard.
    let onReach: (Bool) -> Void
    /// Up was pressed on the title and found nothing, the keyboard having scrolled away.
    let onLeaveUp: () -> Void

    func makeUIView(context: Context) -> SearchSceneView { SearchSceneView() }

    func updateUIView(_ view: SearchSceneView, context: Context) {
        view.results = results
        view.onReach = onReach
        view.onLeaveUp = onLeaveUp
        view.titleHasFocus = titleHasFocus
        view.semanticContentAttribute =
            context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        view.style(
            page: context.environment.themePalette.isLight ? .white : .black,
            isSolid: context.environment.plozzReduceTransparency
        )
        view.show(image)
    }
}

final class SearchSceneView: UIView {
    var results: SearchFocusHandoff?
    var onReach: ((Bool) -> Void)?
    var onLeaveUp: (() -> Void)?
    var titleHasFocus = false {
        didSet { updateGuide() }
    }

    /// Fades toward the results.
    private let across = UIView()
    /// Fades in from the top.
    private let down = UIView()
    private let picture = UIImageView()
    private let acrossFade = CAGradientLayer()
    private let downFade = CAGradientLayer()
    /// Darkens the foot, behind the words.
    private let shade = CAGradientLayer()
    private var page = UIColor.black
    /// With reduced transparency the words stand on the page itself.
    private var isSolid = false
    /// Sends Right from the title back to where focus came from.
    private let guide = UIFocusGuide()
    private weak var lastResult: (any UIFocusItem)?
    private weak var scroll: UIScrollView?
    private var scrolling: NSKeyValueObservation?
    /// The line under the keyboard, before anything has scrolled.
    private var line: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityElementsHidden = true
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        acrossFade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        acrossFade.locations = [0, 0.48, 0.9]
        across.layer.mask = acrossFade
        down.layer.mask = downFade
        addSubview(across)
        across.addSubview(down)
        down.addSubview(picture)
        down.layer.addSublayer(shade)

        addLayoutGuide(guide)
        guide.isEnabled = false
        // Between the words and the first column of results.
        NSLayoutConstraint.activate([
            guide.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 80 + SearchComparedTitle.wordsWidth + 1),
            guide.widthAnchor.constraint(equalToConstant: 58),
            guide.topAnchor.constraint(equalTo: topAnchor),
            guide.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(focusMoved(_:)), name: UIFocusSystem.didUpdateNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(focusStayed(_:)), name: UIFocusSystem.movementDidFailNotification, object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// A poster carries its lettering low down, so artwork taller than wide is darkened sooner.
    private var isPortrait: Bool {
        picture.image.map { $0.size.height > $0.size.width } ?? false
    }

    func style(page: UIColor, isSolid: Bool) {
        guard page != self.page || isSolid != self.isSolid else { return }
        (self.page, self.isSolid) = (page, isSolid)
        setNeedsLayout()
    }

    func show(_ image: UIImage?) {
        shade.isHidden = image == nil
        guard picture.image !== image else { return }
        picture.image = image
        setNeedsLayout()
        // Already there when the view appears, or a short fade in once loaded.
        guard image != nil, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        across.alpha = 0
        UIView.animate(withDuration: 0.35) { self.across.alpha = 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        follow()
        place()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The results may not be on screen yet.
        Task { @MainActor [weak self] in
            guard let self, let window = self.window else { return }
            self.follow()
            self.note(UIFocusSystem.focusSystem(for: window)?.focusedItem)
        }
    }

    private func follow() {
        guard let found = results?.scrollView, found !== scroll else { return }
        scroll = found
        scrolling = found.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.place() }
        }
    }

    /// The top follows the keyboard up the screen; nothing else moves.
    private func place() {
        let offset = scroll.map { $0.contentOffset.y + $0.adjustedContentInset.top } ?? 0
        if offset <= 0.5 || line == 0 { line = safeAreaInsets.top }
        let top = min(bounds.height, max(0, line - max(0, offset)))
        let frame = CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        across.frame = frame
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        acrossFade.startPoint = CGPoint(x: isRightToLeft ? 1 : 0, y: 0.5)
        acrossFade.endPoint = CGPoint(x: isRightToLeft ? 0 : 1, y: 0.5)
        down.frame = across.bounds
        // Portrait artwork is as wide as the area and keeps its top; a scene is centred.
        let size = picture.image?.size ?? .zero
        picture.frame = isPortrait
            ? CGRect(x: 0, y: 0, width: frame.width, height: frame.width * size.height / size.width) : down.bounds
        fadeEnds(at: frame.height > 0 ? min(1, picture.frame.height / frame.height) : 1)
        acrossFade.frame = across.bounds
        downFade.frame = down.bounds
        shade.frame = down.bounds
        CATransaction.commit()
    }

    /// In from the top, and out again where artwork stops short of the foot, so no edge shows.
    private func fadeEnds(at end: CGFloat) {
        let black = UIColor.black.cgColor, gone = UIColor.clear.cgColor
        downFade.colors = [gone, black, black, end < 1 ? gone : black]
        downFade.locations = [0, 0.22, max(0.22, end - 0.12), end].map { NSNumber(value: Double($0)) }
        let clear = page.withAlphaComponent(0).cgColor
        let dense = page.withAlphaComponent(isSolid ? 1 : isPortrait ? 0.96 : 0.92).cgColor
        shade.colors = [clear, clear, dense, dense]
        shade.locations = isPortrait ? [0, 0.38, 0.76, 1] : isSolid ? [0, 0.45, 0.75, 1] : [0, 0.45, 1, 1]
    }

    @objc private func focusMoved(_ notification: Notification) {
        guard window != nil, let context = context(of: notification) else { return }
        follow()
        note(context.nextFocusedItem)
    }

    @objc private func focusStayed(_ notification: Notification) {
        guard window != nil, titleHasFocus, context(of: notification)?.focusHeading.contains(.up) == true else { return }
        onLeaveUp?()
    }

    private func context(of notification: Notification) -> UIFocusUpdateContext? {
        notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
    }

    /// Only the results and the keyboard change whether the title can be entered: its own
    /// menu and page must be able to give focus back to it.
    private func note(_ item: (any UIFocusItem)?) {
        guard let item else { return }
        var environment: (any UIFocusEnvironment)? = item
        while let current = environment, current !== scroll { environment = current.parentFocusEnvironment }
        let isResult = scroll != nil && environment != nil
        if isResult {
            lastResult = item
            updateGuide()
        } else if !isAboveLine(item) {
            return
        }
        // Outside the focus update, which SwiftUI state must not change from.
        Task { @MainActor [weak self] in self?.onReach?(isResult) }
    }

    private func isAboveLine(_ item: any UIFocusItem) -> Bool {
        guard let window else { return false }
        let frame: CGRect
        if let view = item as? UIView {
            // The title's own menu can open up there too, but meets the page only at the window.
            guard Self.page(of: view) === Self.page(of: self) else { return false }
            frame = view.convert(view.bounds, to: window)
        } else if let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace {
            frame = space.convert(item.frame, to: window)
        } else {
            return false
        }
        return frame.midY < convert(CGPoint(x: 0, y: line), to: window).y
    }

    /// The outermost view around one, short of the window.
    private static func page(of view: UIView) -> UIView {
        var outermost = view
        while let parent = outermost.superview, !(parent is UIWindow) { outermost = parent }
        return outermost
    }

    private func updateGuide() {
        let target = titleHasFocus ? lastResult : nil
        guide.preferredFocusEnvironments = target.map { [$0] } ?? []
        guide.isEnabled = target != nil
    }
}
#endif
