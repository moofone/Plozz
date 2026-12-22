#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// What the search looks in; each answers as a guide on tvOS and as a list on iOS. `all` is the default: the channels that air a programme the search
/// names within the chosen time (`LiveTVSearchGuide`), then the channels whose name matches, so a spoken request ("find
/// channels with hockey", "smurfs now") answers without choosing first. `channels` is only the name matches; `programs` only
/// the channels airing a match.
enum PrototypeSearchScope: Hashable {
    case all, channels, programs
}

#if os(iOS)
import UIKit

struct PrototypeToolbarSearch: ViewModifier {
    @Binding var query: String
    @Binding var isPresented: Bool
    let focusRequest: Int
    let submit: () -> Void
    let focusChanged: (Bool) -> Void
    var dismissed: () -> Void = {}

    func body(content: Content) -> some View {
        content
            .background(PrototypeToolbarSearchPresentation(
                query: $query, isPresented: $isPresented, focusRequest: focusRequest,
                submit: submit, focusChanged: focusChanged, dismissed: dismissed
            ))
    }
}

private struct PrototypeToolbarSearchPresentation: UIViewControllerRepresentable {
    @Binding var query: String
    @Binding var isPresented: Bool
    let focusRequest: Int
    let submit: () -> Void
    let focusChanged: (Bool) -> Void
    let dismissed: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var placeholder: String {
        String(localized: LocalizedStringResource("Channels and programs", locale: locale)) // l10n:content — native UIKit field follows the app locale
    }

    func makeUIViewController(context: Context) -> Controller { Controller(configuration: self) }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.configuration = self
        controller.synchronize()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.search.delegate = nil
        controller.search.searchResultsUpdater = nil
        controller.search.searchBar.delegate = nil
        controller.search.isActive = false
        controller.restorePlacement()
    }

    final class Controller: UIViewController, UISearchResultsUpdating, UISearchControllerDelegate, UISearchBarDelegate {
        var configuration: PrototypeToolbarSearchPresentation
        let search = UISearchController(searchResultsController: nil)
        private weak var owner: UIViewController?
        private var previousSearch: UISearchController?
        private var previousPinnedGroup: UIBarButtonItemGroup?
        private var previousLeadingGroups: [UIBarButtonItemGroup] = []
        private var previousTrailingGroups: [UIBarButtonItemGroup] = []
        private var previousPlacement: UINavigationItem.SearchBarPlacement = .automatic
        private var previouslyAllowedToolbar = true
        private var previouslyDefinedContext = false
        private var lastFocusRequest: Int?
        private var synchronizing = false
        private var hasPresentationRequest = false
        private var isDismissing = false
        private var dismissalGeneration = 0
        private lazy var closeItem = UIBarButtonItem(
            barButtonSystemItem: .close, target: self, action: #selector(closeSearch)
        )
        private lazy var closeGroup = UIBarButtonItemGroup(barButtonItems: [closeItem], representativeItem: nil)
        private lazy var clearButton: UIButton = {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            button.tintColor = .tertiaryLabel
            button.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
            button.addTarget(self, action: #selector(clearQuery), for: .touchUpInside)
            return button
        }()

        init(configuration: PrototypeToolbarSearchPresentation) {
            self.configuration = configuration
            super.init(nibName: nil, bundle: nil)
            search.delegate = self
            search.searchResultsUpdater = self
            search.searchBar.delegate = self
            search.searchBar.autocorrectionType = .no
            search.searchBar.autocapitalizationType = .none
            search.searchBar.tintColor = .label
            search.obscuresBackgroundDuringPresentation = false
            search.hidesNavigationBarDuringPresentation = false
            search.automaticallyShowsCancelButton = false
            // Integrated iPad search treats its built-in Clear as Cancel. Keep clearing independent of dismissal.
            search.searchBar.searchTextField.clearButtonMode = .never
            search.searchBar.searchTextField.rightView = clearButton
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            synchronize()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            synchronize()
        }

        func synchronize() {
            guard !synchronizing else { return }
            synchronizing = true
            defer { synchronizing = false }
            if search.searchBar.text != configuration.query { search.searchBar.text = configuration.query }
            search.searchBar.placeholder = configuration.placeholder
            search.searchBar.searchTextField.tintColor = UIColor(configuration.palette.accent)
            closeItem.accessibilityLabel = String(localized: LocalizedStringResource( // l10n:content - UIKit label refreshed with the app locale
                "Close", locale: configuration.locale
            ))
            clearButton.accessibilityLabel = String(localized: LocalizedStringResource( // l10n:content - UIKit label refreshed with the app locale
                "Clear search", locale: configuration.locale
            ))
            search.searchBar.searchTextField.rightViewMode = configuration.query.isEmpty ? .never : .always
            if configuration.isPresented { hasPresentationRequest = true }
            guard isViewLoaded, view.window != nil else { return }
            guard !isDismissing else { return }
            if configuration.isPresented {
                guard let owner = navigationController?.topViewController,
                      view.isDescendant(of: owner.view) else { return }
                if self.owner !== owner {
                    restorePlacement()
                    self.owner = owner
                    let item = owner.navigationItem
                    previousSearch = item.searchController
                    previousPinnedGroup = item.pinnedTrailingGroup
                    previousLeadingGroups = item.leadingItemGroups
                    previousTrailingGroups = item.trailingItemGroups
                    previousPlacement = item.preferredSearchBarPlacement
                    previouslyDefinedContext = owner.definesPresentationContext
                    owner.definesPresentationContext = true
                    if #available(iOS 26.0, *) {
                        previouslyAllowedToolbar = item.searchBarPlacementAllowsToolbarIntegration
                        item.searchBarPlacementAllowsToolbarIntegration = false
                        item.preferredSearchBarPlacement = .integratedButton
                    }
                    // Attach only while searching: the toolbar owns the collapsed Search button.
                    UIView.performWithoutAnimation {
                        item.leadingItemGroups = []
                        item.trailingItemGroups = []
                        item.searchController = search
                        item.pinnedTrailingGroup = closeGroup
                        owner.navigationController?.navigationBar.layoutIfNeeded()
                    }
                }
                if configuration.reduceMotion { UIView.performWithoutAnimation { activateSearch() } }
                else { activateSearch() }
            } else if owner != nil {
                beginDismissal()
            } else if hasPresentationRequest {
                hasPresentationRequest = false
                configuration.dismissed()
            }
        }

        func restorePlacement() {
            dismissalGeneration += 1
            isDismissing = false
            restoreNavigationItem()
        }

        private func restoreNavigationItem() {
            if let owner, owner.navigationItem.searchController === search {
                let item = owner.navigationItem
                item.searchController = previousSearch
                if item.pinnedTrailingGroup === closeGroup { item.pinnedTrailingGroup = previousPinnedGroup }
                item.leadingItemGroups = previousLeadingGroups
                item.trailingItemGroups = previousTrailingGroups
                item.preferredSearchBarPlacement = previousPlacement
                if #available(iOS 26.0, *) {
                    item.searchBarPlacementAllowsToolbarIntegration = previouslyAllowedToolbar
                }
                owner.definesPresentationContext = previouslyDefinedContext
            }
            owner = nil
            previousSearch = nil
            previousPinnedGroup = nil
            previousLeadingGroups = []
            previousTrailingGroups = []
            lastFocusRequest = nil
        }

        private func activateSearch() {
            if !search.isActive { search.isActive = true }
            if lastFocusRequest != configuration.focusRequest {
                lastFocusRequest = configuration.focusRequest
                search.searchBar.becomeFirstResponder()
            }
        }

        func updateSearchResults(for searchController: UISearchController) {
            guard !synchronizing, configuration.isPresented else { return }
            let query = searchController.searchBar.text ?? ""
            if configuration.query != query { configuration.query = query }
        }

        func didPresentSearchController(_ searchController: UISearchController) {
            if configuration.isPresented { search.searchBar.becomeFirstResponder() }
        }

        func willDismissSearchController(_ searchController: UISearchController) {
            if !isDismissing, configuration.isPresented { configuration.isPresented = false }
        }

        private func beginDismissal() {
            guard !isDismissing else { return }
            isDismissing = true
            let bar = owner?.navigationController?.navigationBar
            bar?.layoutIfNeeded()
            dismissalGeneration += 1
            let generation = dismissalGeneration
            // Wait for UIKit's actual bar animations, not just modal-search dismissal or a guessed delay.
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.dismissalGeneration == generation else { return }
                self.finishDismissal()
            }
            let contract = {
                self.search.isActive = false
                self.search.searchBar.resignFirstResponder()
                bar?.layoutIfNeeded()
            }
            if configuration.reduceMotion { UIView.performWithoutAnimation(contract) }
            else { contract() }
            CATransaction.commit()
        }

        private func finishDismissal() {
            if configuration.isPresented {
                restorePlacement()
                synchronize()
                return
            }
            let bar = owner?.navigationController?.navigationBar
            let restore = {
                self.restoreNavigationItem()
                self.hasPresentationRequest = false
                self.configuration.dismissed()
                bar?.layoutIfNeeded()
            }
            guard let bar, !configuration.reduceMotion else {
                UIView.performWithoutAnimation(restore)
                isDismissing = false
                return
            }
            let generation = dismissalGeneration
            // Regular-width UIKit can finish dismissing before it retires the expanded field.
            UIView.transition(with: bar, duration: 0.2, options: .transitionCrossDissolve, animations: restore) { [weak self] _ in
                guard let self, self.dismissalGeneration == generation else { return }
                self.isDismissing = false
                if self.configuration.isPresented { self.synchronize() }
            }
        }

        func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
            configuration.focusChanged(true)
        }

        func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
            configuration.focusChanged(false)
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
            configuration.submit()
        }

        @objc private func closeSearch() {
            configuration.isPresented = false
        }

        @objc private func clearQuery() {
            search.searchBar.text = ""
            if !configuration.query.isEmpty { configuration.query = "" }
            search.searchBar.becomeFirstResponder()
        }
    }
}

struct PrototypeMobileSearchResults: View {
    let model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    let selectCategory: (String) -> Void
    let watch: (LiveTVPrototypeChannel) -> Void
    let details: (LiveTVPrototypeProgram) -> Void
    @State private var position = ScrollPosition(edge: .top)
    @State private var scope: PrototypeSearchScope = .all
    @State private var windowChoice: LiveTVSearchWindow?
    @State private var includesLoops: Bool

    init(
        model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel,
        selectCategory: @escaping (String) -> Void,
        watch: @escaping (LiveTVPrototypeChannel) -> Void,
        details: @escaping (LiveTVPrototypeProgram) -> Void
    ) {
        self.model = model
        self.imports = imports
        self.selectCategory = selectCategory
        self.watch = watch
        self.details = details
        _includesLoops = State(initialValue: model.searchIncludesLoopChannels)
    }

    /// The time the search covers: the viewer's choice, else the time the words say ("smurfs now", "tonight"), else now and
    /// the next three hours (as the tvOS search guide).
    private var window: Binding<LiveTVSearchWindow> {
        Binding(
            get: { windowChoice ?? LiveTVSearchPhrase(model.query).window ?? .standard },
            set: { windowChoice = $0 }
        )
    }

    private var hasWords: Bool { !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                controls
                if scope != .programs {
                    channelResults
                }
                if scope != .channels, hasWords {
                    LiveTVProgramSearchView(
                        imports: imports, model: model, query: model.query,
                        watch: watch, showDetails: details,
                        window: window, includesLoopChannels: includesLoops
                    )
                }
            }
            .padding(.vertical, PrototypeLayout.smallGap)
        }
        .scrollPosition($position)
        .scrollDismissesKeyboard(.interactively)
        .modifier(PrototypeScrollUnderlap())
        .accessibilityIdentifier("live-tv-search-results")
        .onChange(of: model.query) { _, _ in position.scrollTo(edge: .top) }
        .onChange(of: model.category) { _, _ in position.scrollTo(edge: .top) }
        .onChange(of: scope) { _, _ in position.scrollTo(edge: .top) }
        .onChange(of: LiveTVSearchPhrase(model.query).window) { _, _ in
            // Saying a time in the words ("... tonight") overrides the one picked before.
            windowChoice = nil
        }
        .onChange(of: includesLoops) { _, value in model.searchIncludesLoopChannels = value }
    }

    /// What the search looks in (All, Channels, Programs) and, for programmes, whether 24/7 channels answer.
    private var controls: some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
            Picker(selection: $scope) {
                Text("All").tag(PrototypeSearchScope.all)
                Text("Channels").tag(PrototypeSearchScope.channels)
                Text("Programs").tag(PrototypeSearchScope.programs)
            } label: {
                Text("Search in")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("live-tv-search-scope")
            if scope != .channels {
                Menu {
                    Picker(selection: $includesLoops) {
                        Text("Include 24/7").tag(true)
                        Text("Hide 24/7").tag(false)
                    } label: {
                        Text("Include 24/7") // An inline picker shows no label; this reuses an existing key.
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(includesLoops ? "Include 24/7" : "Hide 24/7")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("live-tv-search-loops")
            }
        }
    }

    @ViewBuilder
    private var channelResults: some View {
        if hasWords, scope == .channels {
            PrototypeSearchSummary(channelCount: model.visibleChannels.count, category: model.category)
        }
        if hasWords, !model.matchingCategories.isEmpty {
            PrototypeCategorySearchResults(
                categories: model.matchingCategoryResults, select: selectCategory
            )
        }
        Section {
            if model.visibleChannels.isEmpty {
                Text("No matching channels").foregroundStyle(.secondary)
            }
            ForEach(model.visibleChannels) { channel in
                Button { watch(channel) } label: {
                    HStack(spacing: PrototypeLayout.gap) {
                        PrototypeStationMark(channel: channel, size: 28)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(channel.name).font(.headline)
                            // What is on now, as the tvOS channel result.
                            if let program = model.currentProgram(for: channel.id) {
                                Text(program.title)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("live-tv-channel-channels-\(channel.id)")
            }
        } header: {
            Text("Channels")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
        }
    }
}
#endif

struct PrototypeCategorySearchResults: View {
    let categories: [LiveTVBrowseCategory]
    let select: (String) -> Void
    @Environment(\.themePalette) private var palette
    #if os(tvOS)
    @ScaledMetric(relativeTo: .headline) private var tileHeight: CGFloat = 128
    #else
    @ScaledMetric(relativeTo: .headline) private var tileHeight: CGFloat = 68
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
            Text("Categories")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
            ScrollView(.horizontal) {
                LazyHStack(spacing: PrototypeLayout.gap) {
                    ForEach(categories) { category in
                        PrototypeCategoryTile(name: category.name, count: category.channelCount) {
                            select(category.name)
                        }
                        .frame(width: PrototypeCategoryTile.searchWidth)
                        .accessibilityIdentifier("live-tv-search-category-\(category.name)")
                    }
                }
                .padding(PrototypeLayout.gap)
            }
            .scrollIndicators(.hidden)
            .frame(height: tileHeight + PrototypeLayout.gap * 4)
            .padding(.horizontal, -PrototypeLayout.gap)
        }
        .accessibilityIdentifier("live-tv-search-categories")
    }
}

private struct PrototypeSearchResultsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var prototypeSearchResults: Bool {
        get { self[PrototypeSearchResultsKey.self] }
        set { self[PrototypeSearchResultsKey.self] = newValue }
    }
}

struct PrototypeSearchResults<Content: View>: View {
    let content: Content
    var body: some View { content.environment(\.prototypeSearchResults, true) }
}

struct PrototypeSearchFocusBoundary<Content: View>: View {
    @Environment(\.prototypeSearchResults) private var isSearchResult
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(tvOS)
        if isSearchResult {
            PrototypeSearchRowHost(content: content())
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

#if os(tvOS)
import UIKit

/// Give native Search a row-sized focused UIView, not the entire lazy stack.
/// Its keyboard-collapse scrolling still runs unchanged using this real boundary.
struct PrototypeSearchRowHost<Content: View>: UIViewControllerRepresentable {
    let content: Content

    struct HostedContent: View {
        let content: Content
        let environment: EnvironmentValues
        var body: some View { content.environment(\.self, environment) }
    }

    func makeUIViewController(context: Context) -> UIHostingController<HostedContent> {
        let controller = UIHostingController(rootView: HostedContent(content: content, environment: context.environment))
        controller.view.backgroundColor = .clear
        controller.safeAreaRegions = []
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<HostedContent>, context: Context) {
        controller.rootView = HostedContent(content: content, environment: context.environment)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiViewController: UIHostingController<HostedContent>, context: Context
    ) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiViewController.sizeThatFits(in: CGSize(width: width, height: UIView.layoutFittingExpandedSize.height))
    }
}
#endif

#if os(tvOS)
/// The channels a search names, as buttons that tune: the top of the All results. A long list shows its first rows and
/// offers the full guide of matches.
struct PrototypeChannelSearchResults: View {
    let channels: [LiveTVPrototypeChannel]
    let model: LiveTVPrototypeModel
    let watch: (LiveTVPrototypeChannel) -> Void
    let showAll: () -> Void
    static let limit = 8

    var body: some View {
        if !channels.isEmpty {
            SettingsSectionGroup("Channels") {
                ForEach(channels.prefix(Self.limit)) { channel in
                    Button { watch(channel) } label: {
                        HStack(spacing: PrototypeLayout.gap) {
                            PrototypeStationMark(channel: channel, size: 44)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(channel.name).font(.headline)
                                if let program = model.currentProgram(for: channel.id) {
                                    Text(program.title).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-search-channel-\(channel.id)")
                }
                if channels.count > Self.limit {
                    Button(action: showAll) {
                        Text(
                            "Show all \(channels.count) channels in the guide",
                            comment: "Search results action that opens the Live TV guide filtered to every matching channel, not just the matches previewed here."
                        )
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-search-show-all-channels")
                }
            }
        }
    }
}
#endif
#endif
