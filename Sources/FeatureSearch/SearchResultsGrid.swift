#if os(tvOS)
import CoreModels
import CoreUI
import FeatureSearchCore
import SwiftUI
import UIKit

/// What VoiceOver reads for a search poster, in both grids: its caption, then what its badge means.
enum SearchTileText {
    static func spoken(
        for item: MediaItem, caption: String?, spoilerSettings: SpoilerSettings, seerConnected: Bool, locale: Locale  // l10n:content — finished caption
    ) -> String? {
        var parts = [caption].compactMap { $0 }
        if var label = MediaPlaybackIndicatorState(item).searchBadgeLabel(
            hidesStatus: spoilerSettings.shouldHideThumbnail(for: item), seerConnected: seerConnected
        ) {
            label.locale = locale
            parts.append(String(localized: label)) // l10n:content — accessibility boundary; resolved in the view's locale
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// `nil` leaves the title's own name. A page of one show's episodes doesn't repeat the show.
    static func heading(for item: MediaItem, style: PosterCardView.Style, spoilerSettings: SpoilerSettings, locale: Locale) -> String? {
        guard style == .landscape, item.kind == .episode else { return nil }
        var name = item.title
        if spoilerSettings.shouldHideText(for: item) {
            var masked = spoilerSettings.maskedTitle(for: item)
            masked.locale = locale
            name = String(localized: masked) // l10n:content — finished caption for a UIKit cell, in the view's locale
        }
        return SearchResultList.episodeHeading(item, name: name)
    }

    static func caption(
        for item: MediaItem, style: PosterCardView.Style = .poster, spoilerSettings: SpoilerSettings, locale: Locale
    ) -> String? {
        if style == .landscape { return SearchResultList.episodeDetails(item, locale: locale) }
        return SearchResultList.caption(for: item, episodeDetail: item.episodeCaptionDetail(spoilers: spoilerSettings), locale: locale)
    }
}

/// The results under a header, in one collection view, so focus moves between the two natively
/// and scrolling touches no SwiftUI state. The search keyboard scrolls away; the header then
/// stays at the top and whole rows of results move under it.
struct SearchResultsGrid: UIViewControllerRepresentable {
    var section: SearchSection?
    var columns: Int
    var spoilerSettings: SpoilerSettings
    var header: AnyView
    var headerSpacing: CGFloat
    var footer: AnyView?
    /// `.leading` beside a compared title: artwork and captions then line up with the header's
    /// edges rather than the room around each poster, and rows sit close.
    var captions = PosterCaptionStyle.standard
    /// `.landscape` for the episodes of one show.
    var style = PosterCardView.Style.poster
    var filters: SearchFocusHandoff
    var results: SearchFocusHandoff
    var musicCard: ((MusicSearchHit) -> AnyView)?
    var onSelectPerson: ((SearchPerson) -> Void)?
    var onSelect: (MediaItem) -> Void
    var onFocusChange: (Bool) -> Void
    var onNearEnd: (() -> Void)? = nil
    // Forwarding the whole environment does not subscribe to focus-gate changes.
    @Environment(\.isEnabled) private var isEnabled

    func makeUIViewController(context: Context) -> SearchResultsController {
        let controller = SearchResultsController()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: SearchResultsController, context: Context) {
        var environment = context.environment
        environment.isEnabled = isEnabled
        environment.plozzSearchPosterBadges = true
        controller.update(self, environment: environment)
    }

    static func dismantleUIViewController(_ controller: SearchResultsController, coordinator: ()) {
        controller.stop()
    }
}

final class SearchResultsController: UIViewController, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    typealias Tile = SearchResultList.Tile
    private typealias GroupID = SearchSection.ResultGroup.ID

    private struct Input: Equatable {
        var section: SearchSection?
        var columns = 1
        var style = PosterCardView.Style.poster
        var heldOrder: [String] = []
        var spoilerSettings = SpoilerSettings.default
        var locale = Locale.current
        var seerConnected = false
        var showsMusic = false
        var showsPeople = false
    }

    private enum Kind {
        static let header = "header", footer = "footer", title = "title"
        static let poster = "poster", hosted = "hosted"
    }

    /// The room ``NativeTVLibraryCell`` keeps above its artwork.
    private static let focusClearance = PlozzTheme.Spacing.large

    private(set) lazy var collection = SearchResultsCollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private var dataSource: UICollectionViewDiffableDataSource<SearchSection.ResultGroup.ID, SearchResultList.Tile>!
    private let headerHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let footerHost = UIHostingController(rootView: AnyView(EmptyView()))
    /// Holds the header, moving with the scroll view to stay on screen. The host itself never
    /// moves inside it, so scrolling lays out no SwiftUI.
    private let headerPin = UIView()
    /// Where the results are, for a focus handoff.
    private let region = UIView()
    private let rowAbove = SearchRowAbove()
    private var lastScrolled: CFTimeInterval = 0
    private var settling: Task<Void, Never>?
    private let presses = PosterGridPresses()
    private var tileHosts: [Tile: UIHostingController<AnyView>] = [:]
    private var tileHeights: [Tile: CGFloat] = [:]
    private var environment = EnvironmentValues()
    private var input = Input()
    private(set) var list = SearchResultList()
    private var spoken: [String: String] = [:]
    private var headings: [String: String] = [:]
    private var order = SearchFocusOrder()
    private var grid: SearchResultsGrid?
    private var resultsHaveFocus = false
    private var lastFocused: Tile?
    private var requestedFocus: IndexPath?
    private var rows: [Row] = []
    private var rowsHeight: CGFloat?
    private var firstShownRow = 0
    /// Where the scroll in progress ends.
    private var scrollTarget: CGFloat?
    private var headerHeight: CGFloat = 0
    private var footerHeight: CGFloat = 0
    private var measuredWidth: CGFloat = 0
    private var offscreenCells = Set<ObjectIdentifier>()
    private var prefetches: [Tile: Task<Void, Never>] = [:]
    private var deferredInitialNearEndTask: Task<Void, Never>?
    private var deferredInitialNearEndKey: String?
    private var pendingNavigation: MediaItem?
    private var scrollOwners: [UIViewController] = []
    private var fadedSearchHeaders: [UIView] = []
    /// Stays true after entering the results grid (and when Back jumps from movies to the top-left
    /// filter) until focus returns Up or Back to the top search input.
    private var keepsHeaderCollapsed = false
    private let navigationScrollID = UUID()
    private weak var navigationScroll: TopNavigationScroll?

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        requestedFocus == nil && lastFocused == nil ? super.preferredFocusEnvironments : [collection]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        collection.backgroundColor = .clear
        collection.clipsToBounds = false
        // The keyboard and navigation above arrive as safe area, and the grid scrolls under them.
        collection.contentInsetAdjustmentBehavior = .always
        collection.delegate = self
        collection.prefetchDataSource = self
        collection.register(NativeTVLibraryCell.self, forCellWithReuseIdentifier: Kind.poster)
        collection.register(SearchHostedTileCell.self, forCellWithReuseIdentifier: Kind.hosted)
        for kind in [Kind.header, Kind.footer] {
            collection.register(UICollectionReusableView.self, forSupplementaryViewOfKind: kind, withReuseIdentifier: kind)
        }
        collection.register(SearchSectionTitle.self, forSupplementaryViewOfKind: Kind.title, withReuseIdentifier: Kind.title)
        dataSource = .init(collectionView: collection) { [weak self] collection, path, tile in
            self?.cell(for: tile, at: path, in: collection)
        }
        dataSource.supplementaryViewProvider = { [weak self] collection, kind, path in
            self?.supplementary(kind, at: path, in: collection)
        }
        region.isUserInteractionEnabled = false
        region.layer.zPosition = -1
        collection.insertSubview(region, at: 0)
        headerPin.layer.zPosition = 1
        collection.addSubview(headerPin)
        // Under a lifted poster.
        rowAbove.layer.zPosition = -0.5
        collection.addSubview(rowAbove)
        collection.didLayout = { [weak self] in
            self?.layoutRegion()
            self?.updateRows()
            self?.updateScrollRoom()
            self?.pinHeader()
        }
        view.addSubview(collection)
        for host in [headerHost, footerHost] {
            addChild(host)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.didMove(toParent: self)
        }
        headerPin.addSubview(headerHost.view)
    }

    // MARK: Updating

    func update(_ grid: SearchResultsGrid, environment: EnvironmentValues) {
        loadViewIfNeeded()
        let rearranges = (self.grid?.footer == nil) != (grid.footer == nil)
            || self.grid?.captions != grid.captions || self.grid?.style != grid.style || self.grid?.columns != grid.columns
            || self.environment.plozzMetrics != environment.plozzMetrics
            || self.environment.plozzCardStyle != environment.plozzCardStyle
            || self.environment.plozzCardCaptionsHidden != environment.plozzCardCaptionsHidden
        self.grid = grid
        self.environment = environment
        collection.semanticContentAttribute =
            environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        headerHost.rootView = hosted(measured(grid.header) { [weak self] in self?.setHeaderHeight($0) })
        footerHost.rootView = hosted(measured(grid.footer ?? AnyView(EmptyView())) { [weak self] in self?.setFooterHeight($0) })
        grid.filters.aside = { [weak self] in self?.collection.visibleCells ?? [] }
        grid.filters.prepareCollapsedFilterFocus = { [weak self] in
            self?.prepareCollapsedFilterFocus()
        }
        grid.filters.revealSearchHeader = { [weak self] in
            self?.revealSearchHeader()
        }
        grid.results.aside = { [headerPin] in [headerPin] }
        grid.results.mark(region)
        apply()
        if rearranges {
            tileHeights.removeAll()
            measuredWidth = 0
        }
        view.setNeedsLayout()
    }

    private func apply() {
        guard let grid else { return }
        let next = Input(
            section: grid.section, columns: grid.columns, style: grid.style, heldOrder: order.ids,
            spoilerSettings: grid.spoilerSettings, locale: environment.locale,
            seerConnected: environment.plozzSeerConnected,
            showsMusic: grid.musicCard != nil, showsPeople: grid.onSelectPerson != nil
        )
        var changed: [Tile] = []
        if next != input || dataSource.snapshot().numberOfSections == 0 {
            let previous = list
            let formatsAlike = next.spoilerSettings == input.spoilerSettings && next.locale == input.locale && next.style == input.style
            let speaksAlike = formatsAlike && next.seerConnected == input.seerConnected
            input = next
            // Captions are formatted here, as results arrive, never while scrolling. A title
            // that only moved keeps its own.
            list = SearchResultList(
                section: next.section, columns: next.columns, heldOrder: next.heldOrder,
                showsMusic: next.showsMusic, showsPeople: next.showsPeople
            ) { item in
                let id = item.stablePresentationID
                return formatsAlike && previous.titles[id] == item ? previous.captions[id]
                    : SearchTileText.caption(for: item, style: next.style, spoilerSettings: next.spoilerSettings, locale: next.locale)
            }
            spoken = list.titles.reduce(into: [:]) { result, entry in
                let (id, item) = entry
                result[id] = speaksAlike && previous.titles[id] == item ? spoken[id] : SearchTileText.spoken(
                    for: item, caption: list.captions[id], spoilerSettings: next.spoilerSettings,
                    seerConnected: next.seerConnected, locale: next.locale
                )
            }
            headings = next.style == .poster ? [:] : list.titles.compactMapValues {
                SearchTileText.heading(for: $0, style: next.style, spoilerSettings: next.spoilerSettings, locale: next.locale)
            }
            var snapshot = NSDiffableDataSourceSnapshot<GroupID, Tile>()
            // An empty section keeps the header and footer on screen while there are no results.
            if list.groups.isEmpty { snapshot.appendSections([.ungrouped]) }
            for group in list.groups {
                snapshot.appendSections([group.id])
                snapshot.appendItems(group.tiles, toSection: group.id)
            }
            let shown = Set(dataSource.snapshot().itemIdentifiers)
            changed = snapshot.itemIdentifiers.filter { tile in
                guard shown.contains(tile) else { return false }
                return switch tile {
                case let .title(id): previous.titles[id] != list.titles[id] || previous.captions[id] != list.captions[id]
                case let .music(id): previous.music[id] != list.music[id]
                case let .person(id): previous.people[id] != list.people[id]
                }
            }
            snapshot.reconfigureItems(changed)
            measureTiles(snapshot.itemIdentifiers)
            rowsHeight = nil
            let newBatchKey = firstResultKey(in: list)
            if newBatchKey != deferredInitialNearEndKey {
                deferredInitialNearEndTask?.cancel()
                deferredInitialNearEndTask = nil
                deferredInitialNearEndKey = nil
            }
            let listedTiles = Set(snapshot.itemIdentifiers)
            for tile in Array(prefetches.keys) where !listedTiles.contains(tile) {
                prefetches.removeValue(forKey: tile)?.cancel()
            }
            // Differences only: focus and the scroll position stay where they are.
            dataSource.apply(snapshot, animatingDifferences: false)
            preheatNewlyAddedArtwork(in: snapshot.itemIdentifiers, previouslyShown: shown)
            rowAbove.refresh()
        }
        let reconfigured = Set(changed)
        for cell in collection.visibleCells {
            guard let path = collection.indexPath(for: cell), let tile = dataSource.itemIdentifier(for: path),
                  !reconfigured.contains(tile) else { continue }
            configure(cell, tile)
        }
    }

    private func hosted(_ content: some View) -> AnyView {
        let source = environment
        return AnyView(content.transformEnvironment(\.self) { target in
            target.copyHostedPresentation(from: source, isEnabled: source.isEnabled)
            target.plozzReducePanelGlass = source.plozzReducePanelGlass
        })
    }

    private func measured(_ content: AnyView, height: @escaping (CGFloat) -> Void) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height($0) }
    }

    private func setHeaderHeight(_ height: CGFloat) {
        guard height.isFinite, abs(headerHeight - height) > 0.5 else { return }
        headerHeight = height
        view.setNeedsLayout()
    }

    private func setFooterHeight(_ height: CGFloat) {
        guard height.isFinite, abs(footerHeight - height) > 0.5 else { return }
        footerHeight = height
        view.setNeedsLayout()
    }

    // MARK: Layout

    private var columns: Int { max(1, input.columns) }

    private var captions: PosterCaptionStyle { grid?.captions ?? .standard }

    /// The room around borderless artwork that a column lining up its artwork leaves out.
    /// A framed card lines up by its plate.
    private var outset: CGFloat {
        guard captions == .leading, environment.plozzCardStyle != .framed else { return 0 }
        return environment.plozzMetrics.borderlessCardSideMargin
    }

    /// Between cells; less the room around the artwork, when the artwork is what lines up.
    private var columnSpacing: CGFloat { max(0, environment.plozzMetrics.gridSpacing - 2 * outset) }

    /// Between rows of cells. Rows end 24 pt before the next artwork at the default density, 28 pt
    /// beside a compared title: closer than the Library's, so that two whole rows fit under the
    /// filters with a slice of the next.
    private var rowSpacing: CGFloat {
        let metrics = environment.plozzMetrics
        // Wide pictures leave room for nearly three rows; the third's captions go below the screen
        // rather than being cut through.
        let isWide = input.style == .landscape
        return environment.plozzCardStyle != .framed ? max(0, ((isWide ? 34 : captions == .leading ? 28 : 24) * metrics.scale).rounded() - Self.focusClearance)
            : max(0, metrics.gridSpacing - (30 * metrics.scale).rounded())
    }

    /// How far a focused caption drops into the gap between close rows.
    private var captionDrop: CGFloat {
        environment.plozzCardStyle == .framed || environment.plozzCardCaptionsHidden
            ? 0 : environment.plozzMetrics.nativePosterCaptionFocusTravel
    }

    /// Added between the filters and the first row, for the slice of the row above.
    private var rowAboveRoom: CGFloat { (4 * environment.plozzMetrics.scale).rounded() }

    private var itemWidth: CGFloat {
        let usable = collection.bounds.width - 2 * PlozzTheme.Metrics.screenPadding - CGFloat(columns - 1) * columnSpacing
        let width = usable / CGFloat(columns)
        // Lined-up artwork ends on the column's edge; rounding down would stop short of it.
        return max(1, captions == .leading ? width : floor(width))
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.contentInsetsReference = .none
        return UICollectionViewCompositionalLayout(
            sectionProvider: { [weak self] index, _ in self?.section(at: index) }, configuration: configuration
        )
    }

    private func section(at index: Int) -> NSCollectionLayoutSection {
        let metrics = environment.plozzMetrics
        let group = list.groups.indices.contains(index) ? list.groups[index] : nil
        let width = itemWidth
        let hasPosters = group?.tiles.contains { if case .title = $0 { true } else { false } } == true
        let posterHeight = hasPosters
            ? NativeTVLibraryCell.height(for: width, environment: environment, style: input.style, captions: captions, inCloseRows: true) : 0
        let hostedHeight = group?.tiles.compactMap { tileHeights[$0] }.max().map { $0 + Self.focusClearance } ?? 0
        let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .absolute(width), heightDimension: .fractionalHeight(1)
        ))
        let row = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(
                widthDimension: .fractionalWidth(1), heightDimension: .absolute(max(1, posterHeight, hostedHeight))
            ),
            subitems: [item]
        )
        row.interItemSpacing = .fixed(columnSpacing)
        let section = NSCollectionLayoutSection(group: row)
        section.interGroupSpacing = rowSpacing
        let padding = PlozzTheme.Metrics.screenPadding
        let isTitled = group?.title != nil
        section.contentInsets = .init(
            top: isTitled ? max(0, metrics.gridSpacing - Self.focusClearance) : 0,
            leading: padding, bottom: 0, trailing: padding
        )
        if isTitled {
            section.boundarySupplementaryItems = [.init(
                layoutSize: .init(
                    widthDimension: .fractionalWidth(1), heightDimension: .absolute(ceil(sectionFont.lineHeight))
                ),
                elementKind: Kind.title, alignment: .top
            )]
        }
        return section
    }

    private var sectionFont: UIFont {
        .systemFont(ofSize: environment.plozzMetrics.sectionHeaderFontSize, weight: .bold)
    }

    /// Room above the first row: the header, and the gap under it.
    private var headerSlot: CGFloat {
        let spacing = environment.plozzMetrics.sectionTitleSpacing
        let clearance = list.groups.first?.title == nil ? Self.focusClearance : 0
        return ceil(headerHeight + (grid?.headerSpacing ?? 0) + rowAboveRoom + max(0, spacing - clearance))
    }

    private var footerSlot: CGFloat {
        let footer = grid?.footer == nil ? 0 : footerHeight + PlozzTheme.Spacing.medium
        return ceil(environment.plozzMetrics.sectionTitleSpacing + footer + PlozzTheme.Metrics.screenVerticalPadding)
    }

    private func updateLayoutConfiguration() {
        guard let layout = collection.collectionViewLayout as? UICollectionViewCompositionalLayout else { return }
        let configuration = layout.configuration
        let heights = [Kind.header: max(1, headerSlot), Kind.footer: max(1, footerSlot)]
        let current = Dictionary(
            configuration.boundarySupplementaryItems.map { ($0.elementKind, $0.layoutSize.heightDimension.dimension) },
            uniquingKeysWith: { first, _ in first }
        )
        let gap = environment.plozzMetrics.gridSpacing
        guard current != heights || configuration.interSectionSpacing != gap else { return }
        configuration.interSectionSpacing = gap
        configuration.boundarySupplementaryItems = [(Kind.header, NSRectAlignment.top), (Kind.footer, .bottom)].map { kind, edge in
            .init(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(heights[kind] ?? 1)),
                elementKind: kind, alignment: edge
            )
        }
        layout.configuration = configuration
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frame = view.bounds.insetBy(dx: -outset, dy: 0)
        if collection.frame != frame { collection.frame = frame }
        let width = frame.width
        guard width > 0 else { return }
        if measuredWidth != width {
            measuredWidth = width
            tileHeights.removeAll()
            measureTiles(dataSource.snapshot().itemIdentifiers)
            collection.collectionViewLayout.invalidateLayout()
        }
        let inner = width - 2 * outset
        if headerHeight <= 0 || headerHost.view.bounds.width != inner {
            headerHeight = headerHost.sizeThatFits(in: CGSize(width: inner, height: .greatestFiniteMagnitude)).height
        }
        if grid?.footer != nil, footerHeight <= 0 {
            footerHeight = footerHost.sizeThatFits(in: CGSize(width: inner, height: .greatestFiniteMagnitude)).height
        }
        updateLayoutConfiguration()
        positionHosts()
        collection.setNeedsLayout()
        bindNavigationScroll()
    }

    private func positionHosts() {
        let width = max(0, collection.bounds.width - 2 * outset)
        let header = CGRect(x: outset, y: 0, width: width, height: ceil(headerHeight))
        if headerPin.bounds.size != header.size {
            headerPin.bounds.size = header.size
            headerHost.view.frame = headerPin.bounds
        }
        let footer = CGRect(
            x: outset, y: environment.plozzMetrics.sectionTitleSpacing + PlozzTheme.Spacing.medium,
            width: width, height: grid?.footer == nil ? 0 : ceil(footerHeight)
        )
        if footerHost.view.frame != footer { footerHost.view.frame = footer }
    }

    private func layoutRegion() {
        let top = ceil(headerHeight) + (grid?.headerSpacing ?? 0)
        let bottom = collection.collectionViewLayout.collectionViewContentSize.height
            - footerSlot + environment.plozzMetrics.sectionTitleSpacing
        let inset = PlozzTheme.Metrics.screenPadding
        let frame = list.groups.isEmpty ? .zero
            : CGRect(x: inset, y: top, width: max(0, collection.bounds.width - 2 * inset), height: max(0, bottom - top))
        // Its transform keeps it under the pinned header.
        if region.bounds.size != frame.size { region.bounds.size = frame.size }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if region.center != center { region.center = center }
    }

    // MARK: Cells

    private func cell(for tile: Tile, at path: IndexPath, in collection: UICollectionView) -> UICollectionViewCell {
        let identifier = if case .title = tile { Kind.poster } else { Kind.hosted }
        let cell = collection.dequeueReusableCell(withReuseIdentifier: identifier, for: path)
        offscreenCells.remove(ObjectIdentifier(cell))
        // Dimmed layer by layer: as a group, the cell would be drawn an extra time in every frame.
        cell.layer.allowsGroupOpacity = false
        configure(cell, tile)
        return cell
    }

    private func configure(_ cell: UICollectionViewCell, _ tile: Tile) {
        if case let .title(id) = tile, let cell = cell as? NativeTVLibraryCell, let item = list.titles[id] {
            cell.configure(
                item: item, spoilerSettings: input.spoilerSettings, environment: environment,
                style: input.style, heading: headings[id], caption: list.captions[id], spokenCaption: spoken[id], captions: captions
            )
            cell.onRequestFocus = { [weak self, weak cell] in
                guard let self, let cell, cell.canBecomeFocused, cell.window != nil,
                      let path = self.collection.indexPath(for: cell),
                      let system = UIFocusSystem.focusSystem(for: self.collection) else { return false }
                self.requestedFocus = path
                system.requestFocusUpdate(to: self)
                system.updateFocusIfNeeded()
                self.requestedFocus = nil
                return cell.isFocused
            }
        } else if let cell = cell as? SearchHostedTileCell, let host = host(for: tile) {
            // Level with the artwork beside it.
            cell.hold(host.view, tile: tile, top: sharesRowWithPosters(tile) ? Self.focusClearance : 0, height: tileHeights[tile])
        }
    }

    /// Music and people tiles are few, so each keeps its SwiftUI view for as long as it is listed.
    private func host(for tile: Tile) -> UIHostingController<AnyView>? {
        let content: AnyView
        switch tile {
        case .title:
            return nil
        case let .music(id):
            guard let hit = list.music[id], let musicCard = grid?.musicCard else { return nil }
            content = musicCard(hit)
        case let .person(id):
            guard let hit = list.people[id], let onSelectPerson = grid?.onSelectPerson else { return nil }
            content = AnyView(SearchPersonTile(hit: hit) { onSelectPerson(hit) })
        }
        let root = hosted(
            content
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in
                    self?.setTileHeight($0, for: tile)
                }
        )
        if let host = tileHosts[tile] {
            host.rootView = root
            return host
        }
        let host = UIHostingController(rootView: root)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        addChild(host)
        host.didMove(toParent: self)
        tileHosts[tile] = host
        return host
    }

    private func sharesRowWithPosters(_ tile: Tile) -> Bool {
        list.groups.contains { group in
            group.tiles.contains(tile) && group.tiles.contains { if case .title = $0 { true } else { false } }
        }
    }

    private func setTileHeight(_ height: CGFloat, for tile: Tile) {
        guard abs((tileHeights[tile] ?? 0) - height) > 0.5 else { return }
        tileHeights[tile] = height
        for case let cell as SearchHostedTileCell in collection.visibleCells where cell.tile == tile {
            cell.tileHeight = height
        }
        collection.collectionViewLayout.invalidateLayout()
    }

    private func measureTiles(_ tiles: [Tile]) {
        let listed = Set(tiles)
        for (tile, host) in tileHosts where !listed.contains(tile) {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            tileHosts[tile] = nil
            tileHeights[tile] = nil
        }
        guard collection.bounds.width > 0 else { return }
        for tile in tiles where tileHeights[tile] == nil {
            guard let host = host(for: tile) else { continue }
            tileHeights[tile] = host.sizeThatFits(in: CGSize(width: itemWidth, height: .greatestFiniteMagnitude)).height
        }
    }

    private func supplementary(_ kind: String, at path: IndexPath, in collection: UICollectionView) -> UICollectionReusableView {
        let view = collection.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: path)
        if let view = view as? SearchSectionTitle {
            if list.groups.indices.contains(path.section), var title = list.groups[path.section].title {
                title.locale = environment.locale
                view.label.text = String(localized: title) // l10n:content — UIKit label boundary; resolved in the view's locale
            }
            view.label.font = sectionFont
            view.label.textColor = UIColor(environment.themePalette.primaryText)
            view.inset = PlozzTheme.Metrics.screenPadding + outset
        } else if kind == Kind.footer {
            if footerHost.view.superview !== view { view.addSubview(footerHost.view) }
            positionHosts()
        }
        return view
    }

    // MARK: Prefetching

    private func firstResultKey(in list: SearchResultList) -> String? {
        guard let firstGroup = list.groups.first, let firstTile = firstGroup.tiles.first else { return nil }
        return "\(firstGroup.id)|\(firstTile)"
    }

    private func preheatNewlyAddedArtwork(in tiles: [Tile], previouslyShown: Set<Tile>) {
        var budget = SearchViewModel.initialArtworkPreheatCount(forColumns: input.columns)
        if #available(tvOS 27.0, *), traitCollection.systemPrefersReducedResourceUsage {
            budget = min(budget, columns)
        }
        guard budget > 0 else { return }
        var warmed = 0
        for tile in tiles where !previouslyShown.contains(tile) {
            guard warmed < budget else { break }
            guard case let .title(id) = tile,
                  prefetches[tile] == nil,
                  let item = list.titles[id] else { continue }
            if let task = NativeTVLibraryCell.prefetchArtwork(
                for: item, spoilerSettings: input.spoilerSettings, environment: environment, style: input.style
            ) {
                prefetches[tile] = task
            }
            warmed += 1
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        var paths = indexPaths[...]
        if #available(tvOS 27.0, *), traitCollection.systemPrefersReducedResourceUsage {
            paths = paths.prefix(columns)
        }
        for path in paths {
            guard let tile = dataSource.itemIdentifier(for: path), case let .title(id) = tile,
                  prefetches[tile] == nil, let item = list.titles[id] else { continue }
            prefetches[tile] = NativeTVLibraryCell.prefetchArtwork(
                for: item, spoilerSettings: input.spoilerSettings, environment: environment, style: input.style
            )
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for path in indexPaths {
            guard let tile = dataSource.itemIdentifier(for: path) else { continue }
            prefetches.removeValue(forKey: tile)?.cancel()
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard let tile = dataSource.itemIdentifier(for: indexPath) else { return }
        // The cell's own request shares the prefetched load from here.
        prefetches[tile] = nil
        // A cell shown again without being dequeued resumes the artwork it cancelled.
        if offscreenCells.remove(ObjectIdentifier(cell)) != nil { configure(cell, tile) }
        if let onNearEnd = grid?.onNearEnd {
            let sectionCount = collectionView.numberOfSections
            if sectionCount > 0, indexPath.section == sectionCount - 1 {
                let itemCount = collectionView.numberOfItems(inSection: indexPath.section)
                let threshold = SearchViewModel.prefetchThreshold(forColumns: input.columns)
                if indexPath.item >= itemCount - threshold {
                    if let delay = SearchViewModel.initialPrefetchDeferralDelay(
                        itemCount: itemCount, columns: input.columns
                    ) {
                        let batchKey = firstResultKey(in: list)
                        if deferredInitialNearEndKey != batchKey {
                            if deferredInitialNearEndTask == nil {
                                deferredInitialNearEndKey = batchKey
                                deferredInitialNearEndTask = Task { @MainActor [weak self] in
                                    defer { self?.deferredInitialNearEndTask = nil }
                                    do { try await Task.sleep(for: delay) } catch { return }
                                    guard let self, !Task.isCancelled,
                                          self.deferredInitialNearEndKey == batchKey else { return }
                                    self.grid?.onNearEnd?()
                                }
                            }
                        } else if deferredInitialNearEndTask == nil,
                                  indexPath.item >= itemCount - max(1, input.columns) {
                            onNearEnd()
                        }
                    } else {
                        onNearEnd()
                    }
                }
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        offscreenCells.insert(ObjectIdentifier(cell))
        (cell as? NativeTVLibraryCell)?.cancelArtwork()
    }

    // MARK: Focus and selection

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let tile = context.nextFocusedItem.flatMap(cell(holding:))
            .flatMap(collection.indexPath(for:)).flatMap(dataSource.itemIdentifier(for:))
        let inHeader = tile == nil && context.nextFocusedItem.map {
            !($0 is UICollectionViewCell) && (headerHost.view as any UIFocusEnvironment).contains($0)
        } == true
        if let tile {
            lastFocused = tile
            keepsHeaderCollapsed = true
            presses.moved(in: collection)
        } else {
            presses.left()
            if !inHeader, context.nextFocusedItem != nil {
                keepsHeaderCollapsed = false
                restoreSearchHeaderVisibility()
                let top = -collection.adjustedContentInset.top
                if abs(collection.contentOffset.y - top) > 0.5 {
                    let animated = !UIAccessibility.isReduceMotionEnabled
                    scrollTarget = animated ? top : nil
                    collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: top), animated: animated)
                }
            }
        }
        if context.nextFocusedItem != nil {
            // After the focus update, whose own scroll this replaces.
            Task { @MainActor [weak self] in self?.rest() }
        }
        let focused = tile != nil
        let focusChanged = focused != resultsHaveFocus
        resultsHaveFocus = focused
        updateSearchHeaderVisibility(offset: collection.contentOffset.y, browsing: browsingOffset)
        guard focusChanged else { return }
        order.update(list.titleIDs, isFocused: focused)
        // Outside the focus update: the owner's state change comes back as `update`.
        Task { @MainActor [weak self] in
            guard let self, self.resultsHaveFocus == focused else { return }
            self.grid?.onFocusChange(focused)
            self.apply()
        }
    }

    /// A poster has focus itself; something inside a hosted tile does. Asking every cell on screen
    /// walks up to the window for each, so that comes last.
    private func cell(holding item: any UIFocusItem) -> UICollectionViewCell? {
        if let cell = item as? UICollectionViewCell { return cell.isDescendant(of: collection) ? cell : nil }
        return collection.visibleCells.first { ($0 as any UIFocusEnvironment).contains(item) }
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        if let requestedFocus { return requestedFocus }
        let visible = collectionView.indexPathsForVisibleItems.filter {
            self.collectionView(collectionView, canFocusItemAt: $0)
                && collectionView.cellForItem(at: $0)?.isUserInteractionEnabled != false
                && collectionView.cellForItem(at: $0).map { $0.alpha > 0.3 } == true
                && collectionView.layoutAttributesForItem(at: $0)?.frame.intersects(collectionView.bounds) == true
        }
        let last = lastFocused.flatMap(dataSource.indexPath(for:))
        if let last, visible.contains(last) { return last }
        return visible.min() ?? last
    }

    private func item(at path: IndexPath) -> MediaItem? {
        guard case let .title(id) = dataSource.itemIdentifier(for: path) else { return nil }
        return list.titles[id]
    }

    func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
        // A hosted tile's own control takes focus, not the cell around it.
        environment.isEnabled && item(at: indexPath) != nil
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        environment.isEnabled && item(at: indexPath) != nil
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard environment.isEnabled, let item = item(at: indexPath) else { return }
        (collectionView.cellForItem(at: indexPath) as? NativeTVLibraryCell)?.prepareForSelection()
        grid?.onSelect(item)
    }

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard environment.isEnabled, let path = indexPaths.first, let item = item(at: path),
              let handler = environment.mediaItemActionHandler else { return nil }
        let context = environment.mediaItemActionContext
        let navigator = environment.mediaItemNavigator
        let actions = handler.actions(for: item, context: context).filter { !$0.isNavigation || navigator != nil }
        guard !actions.isEmpty else { return nil }
        let locale = environment.locale
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let makeAction: (MediaItemAction) -> UIAction = { action in
                var title = action.title
                title.locale = locale
                let menuAction = UIAction(
                    title: String(localized: title), image: UIImage(systemName: action.systemImage), // l10n:content — UIKit menu boundary; resolved with the current menu locale
                    attributes: action.isDestructive ? .destructive : []
                ) { [weak self] _ in
                    if action.isNavigation {
                        self?.pendingNavigation = item.navigationTarget(for: action)
                    } else {
                        handler.perform(action, on: item, context: context)
                    }
                }
                if var value = action.accessibilityState {
                    value.locale = locale
                    menuAction.accessibilityValue = String(localized: value) // l10n:content — UIKit accessibility boundary; resolved with the current menu locale
                }
                return menuAction
            }
            let main = actions.filter { !$0.isSetApartInMenu }.map(makeAction)
            let separate = actions.filter(\.isSetApartInMenu).map(makeAction)
            return UIMenu(children: main + (separate.isEmpty ? [] : [UIMenu(options: .displayInline, children: separate)]))
        }
    }

    func collectionView(
        _ collectionView: UICollectionView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        guard let target = pendingNavigation else { return }
        pendingNavigation = nil
        let navigator = environment.mediaItemNavigator
        if let animator {
            animator.addCompletion { navigator?(target) }
        } else {
            navigator?(target)
        }
    }

    // MARK: Keyboard and top navigation

    /// The search keyboard moves off screen with the scroll view that its results controller,
    /// an ancestor of this one, reports as its content.
    private func bindContentScrollView() {
        var owner: UIViewController? = self
        while let current = owner, !(current is UINavigationController), !(current is UITabBarController),
              !(current is UISearchContainerViewController) {
            current.setContentScrollView(collection, for: .top)
            if !scrollOwners.contains(current) { scrollOwners.append(current) }
            owner = current.parent
        }
    }

    private func unbindContentScrollView() {
        for owner in scrollOwners where owner.contentScrollView(for: .top) === collection {
            owner.setContentScrollView(nil, for: .top)
        }
        scrollOwners.removeAll()
    }

    private var scrollOffset: CGFloat { collection.contentOffset.y + collection.adjustedContentInset.top }

    private func bindNavigationScroll() {
        let navigation = view.window == nil ? nil : environment.plozzTopNavigationScroll
        guard navigationScroll !== navigation else { return }
        navigationScroll?.unregister(source: navigationScrollID)
        navigationScroll = navigation
        navigation?.register(source: navigationScrollID, offset: scrollOffset) { [weak self] in
            guard let self else { return }
            self.requestedFocus = nil
            self.lastFocused = nil
            self.firstShownRow = 0
            self.collection.setContentOffset(CGPoint(x: 0, y: -self.collection.adjustedContentInset.top), animated: false)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        navigationScroll?.update(offset: scrollOffset, source: navigationScrollID)
        refreshWhenStill()
    }

    /// Focus scrolls here, by as little as shows the focused row. The resting places win.
    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        if let restingOffset { targetContentOffset.pointee.y = restingOffset }
        scrollTarget = targetContentOffset.pointee.y
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollTarget = nil }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { scrollTarget = nil }

    /// The header rests with the search words and keyboard in view. In the results they are off
    /// screen, the header is at the top, and only whole rows show under it.
    private var restingOffset: CGFloat? {
        guard let window = view.window, let focused = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return nil }
        if !(focused is UICollectionViewCell), (headerHost.view as any UIFocusEnvironment).contains(focused) {
            show(from: 0)
            return keepsHeaderCollapsed ? browsingOffset : -collection.adjustedContentInset.top
        }
        guard let cell = self.cell(holding: focused),
              let path = collection.indexPath(for: cell),
              let row = rows.firstIndex(where: { $0.section == path.section && $0.items.contains(path.item) }) else { return nil }
        show(from: firstRow(showing: row, from: firstShownRow))
        return offset(ofRow: firstShownRow)
    }

    private func prepareCollapsedFilterFocus() {
        keepsHeaderCollapsed = true
        show(from: 0)
        let target = browsingOffset
        let animated = !UIAccessibility.isReduceMotionEnabled
        scrollTarget = animated ? target : nil
        if abs(collection.contentOffset.y - target) > 0.5 {
            collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: target), animated: animated)
        }
        updateSearchHeaderVisibility(offset: target, browsing: target)
    }

    private func revealSearchHeader() {
        keepsHeaderCollapsed = false
        restoreSearchHeaderVisibility()
    }

    /// Never above the top, where a page without a keyboard already starts. Under a breadcrumb the
    /// page begins lower on the screen, and the header moves up to it.
    private var browsingOffset: CGFloat {
        let top = view.window == nil ? 0 : view.convert(collection.frame.origin, to: nil).y
        return max(-collection.adjustedContentInset.top, -Self.browsingMargin, top - Self.browsingTop)
    }

    /// Focus doesn't scroll to what already shows in full, so this does.
    private func rest() {
        if rows.isEmpty && collection.numberOfSections > 0 { updateRows() }
        guard let offset = restingOffset else { return }
        let isMoving = collection.isScrollAnimating || collection.isDragging || collection.isDecelerating
        let end = isMoving ? scrollTarget : nil
        guard abs((end ?? collection.contentOffset.y) - offset) > 0.5 else { return }
        let animated = !UIAccessibility.isReduceMotionEnabled
        scrollTarget = animated ? offset : nil
        collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: offset), animated: animated)
    }

    // MARK: Whole rows

    /// Above the header while browsing. Two rows then fit at the default density.
    private static let browsingMargin: CGFloat = 12
    /// The lowest the header starts on the screen while browsing, leaving 20 pt clearance below
    /// `NavigationRailSearchRootInset`'s 62 pt clip edge so focused filter pills never clip.
    private static let browsingTop: CGFloat = 82

    /// A row of results with the section title above it, in content coordinates.
    private struct Row {
        var section: Int
        var items: Range<Int>
        var top: CGFloat
        var bottom: CGFloat
        /// Its pictures, without the captions.
        var artwork: ClosedRange<CGFloat>
    }

    private func updateRows() {
        let height = collection.collectionViewLayout.collectionViewContentSize.height
        guard rowsHeight != height else { return }
        rowsHeight = height
        let artwork = NativeTVLibraryCell.artworkSize(for: itemWidth, environment: environment, style: input.style).height
        rows = list.groups.indices.flatMap { section -> [Row] in
            let count = list.groups[section].tiles.count
            return stride(from: 0, to: count, by: columns).compactMap { start -> Row? in
                guard section < collection.numberOfSections, start < collection.numberOfItems(inSection: section),
                      let frame = collection.layoutAttributesForItem(at: IndexPath(item: start, section: section))?.frame
                else { return nil }
                let title = start > 0 || list.groups[section].title == nil ? nil : collection
                    .layoutAttributesForSupplementaryElement(ofKind: Kind.title, at: IndexPath(item: 0, section: section))
                let top = frame.minY + Self.focusClearance
                return Row(
                    section: section, items: start..<min(start + columns, count),
                    top: title?.frame.minY ?? top, bottom: frame.maxY + captionDrop,
                    artwork: top...max(top, min(top + artwork, frame.maxY))
                )
            }
        }
        firstShownRow = min(firstShownRow, max(0, rows.count - 1))
        refreshWhenStill()
    }

    private func offset(ofRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return browsingOffset }
        return browsingOffset + rows[row].top - rows[0].top
    }

    /// The least scrolling that shows a row whole.
    private func firstRow(showing row: Int, from first: Int) -> Int {
        var first = min(first, row)
        while first < row, rows[row].bottom > offset(ofRow: first) + collection.bounds.height { first += 1 }
        return first
    }

    /// Up from a lower row goes to the row above it, which is behind the header by then.
    private func show(from row: Int) {
        firstShownRow = row
        if headerPin.isUserInteractionEnabled != (row == 0) { headerPin.isUserInteractionEnabled = row == 0 }
    }

    /// Runs on every step of a scroll: positions and opacity only, nothing is laid out or drawn.
    private func pinHeader() {
        let offset = collection.contentOffset.y, browsing = browsingOffset
        let pin = max(0, offset - browsing)
        let center = CGPoint(x: collection.bounds.midX, y: headerPin.bounds.height / 2 + pin)
        if headerPin.center != center { headerPin.center = center }
        let transform = CGAffineTransform(translationX: 0, y: pin)
        if region.transform != transform { region.transform = transform }
        guard let first = rows.first else { return }
        let top = first.top + pin, end = offset + collection.bounds.height
        let artwork = first.artwork.upperBound - first.artwork.lowerBound
        for cell in collection.visibleCells {
            let start = cell.center.y - cell.bounds.height / 2 + Self.focusClearance
            // A wide picture without its caption is a row cut off, too.
            let captions = input.style == .landscape ? max(1, cell.bounds.height - Self.focusClearance - artwork) : 0
            fade(cell, top: start, above: top, shown: captions > 0 ? (end - start - artwork) / captions : (end - start) / max(1, artwork))
        }
        for title in collection.visibleSupplementaryViews(ofKind: Kind.title) {
            fade(title, top: title.frame.minY, above: top, shown: 1)
        }
        pinRowAbove(first, artwork: artwork, pin: pin, moved: offset - browsing)
        updateSearchHeaderVisibility(offset: offset, browsing: browsing)
    }

    /// Under the pinned sidebar's top inset, UIKit's search keyboard still peeks into the top of
    /// the screen at `browsingOffset`. Hide the search bar + keyboard branch visually via layer
    /// transform while keeping it focus-reachable when pressing Up from the filter row.
    private func updateSearchHeaderVisibility(offset: CGFloat, browsing: CGFloat) {
        let shouldHide = keepsHeaderCollapsed || resultsHaveFocus
        let headers = SearchHeaderChrome.headerViews(for: view)
        if !headers.isEmpty { fadedSearchHeaders = headers }
        SearchHeaderChrome.setHidden(shouldHide, on: fadedSearchHeaders)
    }

    private func restoreSearchHeaderVisibility() {
        SearchHeaderChrome.setHidden(false, on: fadedSearchHeaders)
        fadedSearchHeaders.removeAll()
    }

    /// Fills room that is there anyway: under the filters, clear of the lifted poster below it.
    private func pinRowAbove(_ first: Row, artwork: CGFloat, pin: CGFloat, moved: CGFloat) {
        let lift = artwork * (NativeTVLibraryCell.focusGrowth - 1) / 2
        let bottom = first.top - lift - 4
        let height = min((22 * environment.plozzMetrics.scale).rounded(), bottom - ceil(headerHeight) - 1).rounded(.down)
        let size = CGSize(width: collection.bounds.width, height: max(0, height))
        if rowAbove.bounds.size != size { rowAbove.bounds.size = size }
        let center = CGPoint(x: collection.bounds.midX, y: bottom - size.height / 2 + pin)
        if rowAbove.center != center { rowAbove.center = center }
        // Half a point: an offset rounded down to a pixel is still that row's.
        let row = rows.lastIndex { $0.top - first.top <= moved + 0.5 } ?? 0
        let pitch = rows.indices.contains(row + 1) ? rows[row + 1].top - rows[row].top : 0
        let progress = pitch > 0 ? min(1, max(0, (moved - rows[row].top + first.top) / pitch)) : 0
        rowAbove.show(before: row, progress: progress) { [self] number in
            guard rows.indices.contains(number) else { return [] }
            let cells = rows[number].items.map { collection.cellForItem(at: IndexPath(item: $0, section: rows[number].section)) }
            guard !cells.contains(nil) else { return nil }
            return cells.compactMap { cell in
                (cell as? NativeTVLibraryCell).map { .init(frame: $0.shownPosterFrame, image: $0.shownPoster) }
            }
        }
    }

    /// The least that focus still finds.
    private static let faintest: CGFloat = 0.012

    /// Fades what goes behind the header, which has no background to hide it. Focus skips a
    /// clear view, and the row above has to be there to go back to, so once it has faded its
    /// contents are moved out of sight instead.
    ///
    /// A row cut off by the bottom of the screen is dimmed instead, `shown` being how much of its
    /// pictures there is room for.
    private func fade(_ view: UIView, top: CGFloat, above start: CGFloat, shown: CGFloat) {
        let dimmed = SearchRowAbove.dimmed + (1 - SearchRowAbove.dimmed) * min(1, max(0, shown))
        let alpha = min(dimmed, max(Self.faintest, 1 - max(0, start - top - 0.5) / 140))
        // The layer's own: setting a view's looks up the tree for its focus system, for every poster.
        if abs(view.layer.opacity - Float(alpha)) > 0.001 { view.layer.opacity = Float(alpha) }
        // Checked apart from the opacity, which UIKit sets back by itself when a cell is used again.
        let isHidden = alpha <= Self.faintest
        if CATransform3DIsIdentity(view.layer.sublayerTransform) == isHidden {
            view.layer.sublayerTransform = isHidden ? CATransform3DMakeTranslation(0, -20_000, 0) : CATransform3DIdentity
        }
    }

    /// Waits out a scroll with one task, however many steps the scroll takes, then shows the row
    /// above with any artwork that arrived meanwhile.
    private func refreshWhenStill() {
        lastScrolled = CACurrentMediaTime()
        guard settling == nil else { return }
        settling = Task { [weak self] in
            while let self, !Task.isCancelled {
                let still = CACurrentMediaTime() - self.lastScrolled
                if still >= 0.4 {
                    self.settling = nil
                    self.rowAbove.refresh()
                    self.pinHeader()
                    return
                }
                try? await Task.sleep(for: .seconds(0.4 - still))
            }
        }
    }

    /// Room for the last rows to stop at the top, and a short page to scroll the keyboard away.
    private func updateScrollRoom() {
        let insets = collection.adjustedContentInset
        let below = insets.bottom - collection.contentInset.bottom
        let content = collection.collectionViewLayout.collectionViewContentSize.height
        let last = rows.isEmpty ? 0 : offset(ofRow: firstRow(showing: rows.count - 1, from: 0))
        let room = rows.isEmpty ? 0 : max(0, ceil(collection.bounds.height + last - content - below))
        if collection.contentInset.bottom != room { collection.contentInset.bottom = room }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        bindContentScrollView()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        bindContentScrollView()
        bindNavigationScroll()
        refreshWhenStill()
        for cell in collection.visibleCells {
            if let path = collection.indexPath(for: cell), let tile = dataSource.itemIdentifier(for: path) {
                configure(cell, tile)
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stop()
    }

    func stop() {
        presses.left()
        settling?.cancel()
        settling = nil
        deferredInitialNearEndTask?.cancel()
        deferredInitialNearEndTask = nil
        deferredInitialNearEndKey = nil
        navigationScroll?.unregister(source: navigationScrollID)
        navigationScroll = nil
        restoreSearchHeaderVisibility()
        unbindContentScrollView()
        for task in prefetches.values { task.cancel() }
        prefetches.removeAll()
        guard isViewLoaded else { return }
        for cell in collection.visibleCells { (cell as? NativeTVLibraryCell)?.cancelArtwork() }
    }
}

final class SearchResultsCollectionView: UICollectionView {
    var didLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?()
    }
}

private final class SearchHostedTileCell: UICollectionViewCell {
    private(set) var tile: SearchResultList.Tile?
    private weak var hosted: UIView?
    private var top: CGFloat = 0
    var tileHeight: CGFloat? {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        contentView.clipsToBounds = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var canBecomeFocused: Bool { false }

    func hold(_ view: UIView, tile: SearchResultList.Tile, top: CGFloat, height: CGFloat?) {
        if view.superview !== contentView {
            for other in contentView.subviews { other.removeFromSuperview() }
            contentView.addSubview(view)
        }
        hosted = view
        self.tile = tile
        self.top = top
        tileHeight = height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Another cell may have taken the view since.
        guard let hosted, hosted.superview === contentView else { return }
        let frame = CGRect(x: 0, y: top, width: contentView.bounds.width,
                           height: tileHeight ?? max(0, contentView.bounds.height - top))
        if hosted.frame != frame { hosted.frame = frame }
    }
}

private final class SearchSectionTitle: UICollectionReusableView {
    let label = UILabel()
    var inset: CGFloat = 0 {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .natural
        label.accessibilityTraits = .header
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.semanticContentAttribute = superview?.semanticContentAttribute ?? .unspecified
        label.frame = bounds.insetBy(dx: inset, dy: 0)
    }
}
#endif
