#if os(tvOS)
import CoreModels
import SwiftUI
import TVUIKit
import UIKit

public final class NativeTVLibraryCell: UICollectionViewCell, DetailTransitionFocusRequesting {
    public private(set) var item: MediaItem?
    public var onRequestFocus: (() -> Bool)?
    private var environment = EnvironmentValues()
    private var spoilerSettings = SpoilerSettings.default
    private var style = PosterCardView.Style.poster
    private var captionStyle = PosterCaptionStyle.standard
    private var heading: String? // l10n:content — finished caption
    private var subtitle: String?  // l10n:content — a caller's finished caption
    private var artwork: UIImage?
    private var artworkReferences: [ArtworkReference] = []
    private var artworkDisplayIdentity: ArtworkDisplayIdentity?
    private var imageTask: Task<Void, Never>?
    private var compositeTask: Task<Void, Never>?
    private var imageRevision = UUID()
    private let caption = SystemPosterCaption.CaptionView()
    /// Only while the cell isn't composited. Even hidden, it would answer every focus move.
    private var nativeArtwork: TVMediaItemContentView?
    private let plate = UIView()
    private let marker = DetailTransitionSourceView()
    private let entryFocusRegion = NavigationEntryFocusRegionView()
    private let source = DetailTransitionSourceReference()
    private var overlay: (UIView & UIContentView)?
    private var removalOverlay: UIView?
    private var overlayFocused = false
    private var inputs: Inputs?
    private var isConfiguredForDisplay = false
    private var compositedArtwork: PosterLiftView?
    private var compositeKey: NativeLibraryPosterBitmap.Key?
    private weak var compositeSource: UIImage?
    private var compositeItem: String?
    private enum ArtworkPresentation { case empty, placeholder, image }
    private var displayedArtwork: ArtworkPresentation = .empty
    private weak var revealSurface: UIView?
    private var needsCompositeUpdate = true

    private var usesCompositedArtwork: Bool {
        (environment.compositedLibraryPosters || environment.plozzSearchPosterBadges || item.map {
            $0.isPersonalVideo || PosterCardPresentation.preservesContainerArtwork(for: $0.kind)
        } == true)
            && environment.plozzCardFocusStyle.usesSystemEffect
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        contentView.clipsToBounds = false
        backgroundConfiguration = .clear()
        addSubview(plate)
        sendSubviewToBack(plate)
        // UIKit owns contentView's full-cell size; the artwork, below the caption, excludes it.
        addSubview(caption)
        addSubview(marker)
        addSubview(entryFocusRegion)
        entryFocusRegion.preference = .content
        entryFocusRegion.nativeFocusItem = self
        caption.isUserInteractionEnabled = false
        marker.isUserInteractionEnabled = false
        marker.accessibilityElementsHidden = true
        marker.reference = source
        source.view = marker
        source.focusRequester = self
        isAccessibilityElement = true
        accessibilityTraits = .button
        NotificationCenter.default.addObserver(self, selector: #selector(metadataChanged(_:)),
                                               name: .mediaItemDidMutate, object: nil)
    }

    @objc private func metadataChanged(_ notification: Notification) {
        guard isConfiguredForDisplay, let item, let mutation = MediaItemMutation.from(notification),
              mutation.refreshedMetadata != nil, mutation.matches(accountID: item.sourceAccountID, itemID: item.id) else { return }
        artworkDisplayIdentity = nil
        configure(item: mutation.applied(to: item), spoilerSettings: spoilerSettings, environment: environment,
                  style: style, isPendingRemoval: removalOverlay != nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var canBecomeFocused: Bool { isConfiguredForDisplay && environment.isEnabled }

    /// How much larger a poster gets with focus.
    public static let focusGrowth = PosterLiftView.growth

    /// The picture on screen, already drawn at its size with its marks, for showing a part of it elsewhere.
    public var shownPoster: CGImage? { compositedArtwork?.picture.image?.cgImage }

    /// Where that picture is at rest, beside this cell.
    public var shownPosterFrame: CGRect {
        guard let poster = compositedArtwork else { return .zero }
        return CGRect(
            x: center.x - bounds.width / 2 + poster.frame.minX, y: center.y - bounds.height / 2 + poster.frame.minY,
            width: poster.bounds.width, height: poster.bounds.height
        )
    }

    /// The poster alone, at rest, for a cell this wide.
    public static func artworkSize(
        for width: CGFloat, environment: EnvironmentValues, style: PosterCardView.Style = .poster
    ) -> CGSize {
        let metrics = environment.plozzMetrics
        let inset = environment.plozzCardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin
        let artwork = max(1, width - inset * 2)
        return CGSize(width: artwork, height: artwork * (style == .poster ? 1.5 : 9.0 / 16.0))
    }

    public static func height(
        for width: CGFloat, environment: EnvironmentValues, style: PosterCardView.Style = .poster,
        captions: PosterCaptionStyle = .standard, inCloseRows: Bool = false
    ) -> CGFloat {
        let metrics = environment.plozzMetrics
        let size = artworkSize(for: width, environment: environment, style: style)
        // Close rows leave a focused caption to drop into the gap. A framed card keeps its
        // plate under the caption wherever it goes.
        let isClose = (inCloseRows || captions == .leading) && environment.plozzCardStyle != .framed
        if environment.plozzCardCaptionsHidden {
            return size.height + focusClearance * (isClose ? 1 : 2)
        }
        let fonts = captionFonts(captions, metrics: metrics)
        let lines = size.height + focusClearance + captionSpacing(captions, metrics: metrics)
            + ceil(fonts.title.lineHeight) + 2 + ceil(fonts.subtitle.lineHeight)
        return isClose ? lines : lines + metrics.nativePosterCaptionFocusTravel + metrics.posterCaptionInset
    }

    private static func captionFonts(
        _ captions: PosterCaptionStyle, metrics: PlozzMetrics
    ) -> (title: UIFont, subtitle: UIFont) {
        let title = captions == .leading ? PosterCaptionStyle.leadingTitleSize(metrics) : metrics.cardTitleFontSize
        return (.systemFont(ofSize: title, weight: .semibold), .systemFont(ofSize: metrics.cardSubtitleFontSize))
    }

    private static func captionSpacing(_ captions: PosterCaptionStyle, metrics: PlozzMetrics) -> CGFloat {
        captions == .leading ? (13 * metrics.scale).rounded() : metrics.nativePosterCaptionSpacing
    }

    /// `heading` replaces the item's own name, `caption` its subtitle, and `spokenCaption` what VoiceOver reads for it.
    public func configure(
        item: MediaItem?, spoilerSettings: SpoilerSettings, environment: EnvironmentValues,
        style: PosterCardView.Style = .poster, isPendingRemoval: Bool = false,
        heading: String? = nil, // l10n:content — finished captions
        caption: String? = nil, spokenCaption: String? = nil, // l10n:content — finished captions
        captions: PosterCaptionStyle = .standard
    ) {
        let next = Inputs(
            item: item, spoilerSettings: spoilerSettings, look: Look(environment), style: style,
            isPendingRemoval: isPendingRemoval,
            heading: heading, caption: caption, spokenCaption: spokenCaption, captions: captions
        )
        // Grids configure on display and on every update of the screen around them. Most change
        // nothing here. The hosted overlay reads the whole environment, so it always updates.
        if inputs == next, usesCompositedArtwork {
            self.environment = environment
            return
        }
        inputs = next
        let styleChanged = self.style != style
        self.style = style
        captionStyle = captions
        isConfiguredForDisplay = true
        self.item = item
        self.spoilerSettings = spoilerSettings
        self.environment = environment
        self.heading = heading
        subtitle = caption
        #if DEBUG
        accessibilityIdentifier = usesCompositedArtwork
            ? "native-library-poster-composited" : "native-library-poster-baseline"
        #endif
        source.itemKey = item?.stablePresentationID ?? ""
        source.artworkPolicy = environment.plozzArtworkPolicy.forArea(.details)
        source.cornerRadius =
            environment.plozzCardStyle == .framed
            ? PlozzTheme.Metrics.posterArtCornerRadius : environment.plozzMetrics.posterCardCornerRadius
        accessibilityLabel = heading ?? item?.posterCaptionTitle(spoilerSettings: spoilerSettings).resolve(locale: environment.locale)
            ?? loadingTitle
        accessibilityValue = spokenCaption ?? caption ?? item?.posterCaptionSubtitle()
        if let item, var countLabel = MediaPlaybackIndicatorState(item).episodeCountAccessibilityLabel(
            enabled: environment.plozzShowsUnwatchedEpisodeCount,
            hidesStatus: spoilerSettings.shouldHideThumbnail(for: item)
        ) {
            countLabel.locale = environment.locale
            let count = String(localized: countLabel) // l10n:content — UIKit accessibility boundary; resolved from the current environment
            accessibilityValue = [accessibilityValue, count].compactMap { $0 }.joined(separator: ", ")
        }
        accessibilityTraits = item == nil || !environment.isEnabled ? [.button, .notEnabled] : .button
        accessibilityHint = nil
        if item?.kind == .folder {
            var value = LocalizedStringResource("Folder")
            var hint = LocalizedStringResource("Open folder")
            value.locale = environment.locale
            hint.locale = environment.locale
            accessibilityValue = String(localized: value) // l10n:content — UIKit boundary; resolved with the current environment locale on every update
            accessibilityHint = String(localized: hint) // l10n:content — UIKit boundary; resolved with the current environment locale on every update
        }
        setPendingRemoval(isPendingRemoval)
        if isPendingRemoval {
            var status = WatchlistRemovalOverlay.status
            status.locale = environment.locale
            accessibilityValue = String(localized: status) // l10n:content — UIKit accessibility boundary
        }
        accessibilityElementsHidden = false
        let request = item.map {
            ArtworkRequest(item: $0, style: style, spoilerSettings: spoilerSettings, environment: environment)
        }
        let references = request?.references ?? []
        let variant: ArtworkImageVariant = style == .poster ? .posterCard : .landscapeCard
        let maxAspect = request?.maxAspectRatio
        let prefersPrimaryReference = request?.prefersPrimaryReference ?? false
        let fallback = request?.fallback
        let prefersOnline = (request?.policy ?? environment.plozzArtworkPolicy).prefersOnlineArtwork
        let displayIdentity = ArtworkDisplayIdentity(
            subject: request?.subject, policy: request?.policyIdentity ?? environment.plozzArtworkPolicy.identity,
            references: references, variant: variant, maxAspectRatio: maxAspect,
            prefersPrimaryReference: prefersPrimaryReference
        )
        let identity = request?.subject
        let retainsSelection = identity != nil && artwork != nil && displayIdentity == artworkDisplayIdentity
        if !retainsSelection && (styleChanged || references != artworkReferences || artworkDisplayIdentity != displayIdentity) {
            stopArtworkFade()
            artworkDisplayIdentity = displayIdentity
            imageTask?.cancel()
            artworkReferences = references
            // Adopt only the first candidate synchronously. A cached fallback must
            // never overtake a preferred image that has not finished loading.
            if prefersPrimaryReference || !(prefersOnline && fallback != nil),
               let reference = references.first, case .remote(let url) = reference {
                artwork = ArtworkImageCache.shared.cachedImage(for: url, variant: variant)
            } else {
                // Even cached artwork from network files must pass the resolver's
                // access check.
                artwork = nil
            }
            if let artwork, artwork.size.height <= 0
                || maxAspect.map({ artwork.size.width / artwork.size.height > $0 }) == true {
                self.artwork = nil
            }
            let revision = UUID()
            imageRevision = revision
            if artwork == nil, !references.isEmpty || fallback != nil {
                imageTask = Task { [weak self] in
                    let result = await ArtworkFirstPaintResolver.resolve(
                        references: references, prefersPrimaryReference: prefersPrimaryReference,
                        variant: variant, maxAspectRatio: maxAspect,
                        asyncOnlineURL: fallback.map { resolve in
                            {
                                await ArtworkSession.artworkResolveLimiter.run {
                                    guard !Task.isCancelled else { return nil }
                                    return await resolve()
                                }
                            }
                        },
                        prefersOnlineArtwork: prefersOnline
                    )
                    guard !Task.isCancelled, let self, self.imageRevision == revision else { return }
                    self.artwork = result?.image
                    self.updateOverlay()
                    self.setNeedsUpdateConfiguration()
                }
            }
        }
        updateOverlay()
        updateCaption(focused: isFocused, animated: false)
        setNeedsUpdateConfiguration()
        setNeedsLayout()
    }

    /// Everything `configure` was given that decides what the cell shows.
    private struct Inputs: Equatable {
        let item: MediaItem?
        let spoilerSettings: SpoilerSettings
        let look: Look
        let style: PosterCardView.Style
        let isPendingRemoval: Bool
        let heading: String? // l10n:content — finished captions
        let caption: String? // l10n:content — finished captions
        let spokenCaption: String? // l10n:content — finished captions
        let captions: PosterCaptionStyle
    }

    /// The parts of the environment a composited cell reads. Anything new it reads belongs here.
    private struct Look: Equatable {
        let metrics: PlozzMetrics
        let palette: ThemePalette
        let artworkPolicy: ArtworkPresentationPolicy
        let cardStyle: CardStyle
        let focusStyle: CardFocusStyle
        let captionsHidden: Bool
        let watchIndicator: WatchStatusIndicator
        let watchIndicatorColor: WatchIndicatorColor
        let episodeCountStyle: EpisodeCountBadgeStyle
        let showsEpisodeCount: Bool
        let showsProgressBars: Bool
        let isSearchPoster: Bool
        let seerConnected: Bool
        let isEnabled: Bool
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let isComposited: Bool
        let locale: Locale
        let layoutDirection: LayoutDirection
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let dynamicTypeSize: DynamicTypeSize
        let legibilityWeight: LegibilityWeight?

        init(_ environment: EnvironmentValues) {
            metrics = environment.plozzMetrics
            palette = environment.themePalette
            artworkPolicy = environment.plozzArtworkPolicy
            cardStyle = environment.plozzCardStyle
            focusStyle = environment.plozzCardFocusStyle
            captionsHidden = environment.plozzCardCaptionsHidden
            watchIndicator = environment.plozzWatchStatusIndicator
            watchIndicatorColor = environment.plozzWatchIndicatorColor
            episodeCountStyle = environment.plozzEpisodeCountBadgeStyle
            showsEpisodeCount = environment.plozzShowsUnwatchedEpisodeCount
            showsProgressBars = environment.plozzShowsProgressBars
            isSearchPoster = environment.plozzSearchPosterBadges
            seerConnected = environment.plozzSeerConnected
            isEnabled = environment.isEnabled
            reduceMotion = environment.accessibilityReduceMotion
            reduceTransparency = environment.plozzReduceTransparency || environment.accessibilityReduceTransparency
            isComposited = environment.compositedLibraryPosters
            locale = environment.locale
            layoutDirection = environment.layoutDirection
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            dynamicTypeSize = environment.dynamicTypeSize
            legibilityWeight = environment.legibilityWeight
        }
    }

    /// What a cell shows for an item, also used to fetch it ahead of the cell.
    @MainActor
    private struct ArtworkRequest {
        let references: [ArtworkReference]
        let maxAspectRatio: CGFloat?
        let policy: ArtworkPresentationPolicy
        let prefersPrimaryReference: Bool
        let fallback: (@Sendable () async -> URL?)?
        let policyIdentity: String
        let subject: String?

        init(item: MediaItem, style: PosterCardView.Style, spoilerSettings: SpoilerSettings, environment: EnvironmentValues) {
            let hidesThumbnail = item.kind == .episode && spoilerSettings.shouldHideThumbnail(for: item)
            let inheritedPolicy = environment.plozzArtworkPolicy
            references = RefreshedArtwork.shared.resolve(
                hidesThumbnail
                    ? item.protectedSeriesArtworkReferences(prefersPortrait: true)
                    : CardArtworkPolicy.standard.references(for: item, style: style, policy: inheritedPolicy)
            )
            maxAspectRatio = PosterCardPresentation.maximumAspectRatio(for: item, style: style)
            policy = CardArtworkPolicy.standard.presentationPolicy(for: item, style: style, inheriting: inheritedPolicy)
            prefersPrimaryReference = CardArtworkPolicy.standard.prefersPrimaryReference(
                for: item, style: style, policy: inheritedPolicy
            )
            fallback = CardArtworkPolicy.standard.limitedArtworkFallback(for: item, style: style, policy: inheritedPolicy)
            policyIdentity = policy.identity + (prefersPrimaryReference ? "|primary-key-art" : "")
                + (hidesThumbnail ? "|spoiler-hidden" : "")
            subject = CardArtworkPolicy.standard.pinIdentity(for: item)
        }
    }

    /// Warms the cache with the image a poster cell for `item` asks for first. Cancel the task
    /// once the item is no longer about to be shown.
    public static func prefetchArtwork(
        for item: MediaItem, spoilerSettings: SpoilerSettings, environment: EnvironmentValues, style: PosterCardView.Style = .poster
    ) -> Task<Void, Never>? {
        ArtworkRequest(item: item, style: style, spoilerSettings: spoilerSettings, environment: environment)
            .references.first.flatMap { ArtworkImageCache.shared.prefetch($0, variant: style == .poster ? .posterCard : .landscapeCard) }
    }
    public override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        if usesCompositedArtwork {
            nativeArtwork?.removeFromSuperview()
            nativeArtwork = nil
            if compositedArtwork == nil {
                compositedArtwork = PosterLiftView(effect: .suited(to: environment.plozzHardwareTier))
                compositedArtwork?.setLifted(isFocused, with: nil)
            }
            if let compositedArtwork, compositedArtwork.superview !== self {
                insertSubview(compositedArtwork, belowSubview: caption)
            }
            let palette = environment.themePalette
            compositedArtwork?.outlineColor = palette.isLight ? UIColor(palette.primaryText) : .white
            source.nativeArtworkView = compositedArtwork?.picture
            setNeedsLayout()
            return
        }
        compositeTask?.cancel()
        compositeTask = nil
        compositedArtwork?.removeFromSuperview()
        compositedArtwork = nil
        compositeKey = nil
        compositeItem = nil
        let nativeArtwork = self.nativeArtwork
            ?? TVMediaItemContentView(configuration: TVMediaItemContentConfiguration.wideCell())
        if nativeArtwork.superview !== self {
            insertSubview(nativeArtwork, belowSubview: caption)
            self.nativeArtwork = nativeArtwork
            setNeedsLayout()
        }
        var configuration = TVMediaItemContentConfiguration.wideCell()
        configuration.image = artwork ?? Self.placeholder
        configuration.overlayView = overlay
        willDisplayArtwork(artwork, in: nativeArtwork)
        nativeArtwork.configuration = configuration.updated(for: state)
        source.nativeArtworkView = nativeArtwork
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let metrics = environment.plozzMetrics
        let framed = environment.plozzCardStyle == .framed
        let inset = framed ? metrics.cardInset : metrics.borderlessCardSideMargin
        let width = max(1, bounds.width - inset * 2)
        let scale = traitCollection.displayScale
        let aspectHeight = style == .poster ? 1.5 : 9.0 / 16.0
        let size = usesCompositedArtwork
            ? CGSize(width: ceil(width * scale) / scale, height: ceil(width * aspectHeight * scale) / scale)
            : CGSize(width: width, height: width * aspectHeight)
        let artworkFrame = CGRect(x: inset, y: Self.focusClearance, width: size.width, height: size.height)
        if usesCompositedArtwork, let compositedArtwork {
            if compositedArtwork.frame != artworkFrame { compositedArtwork.frame = artworkFrame }
            if needsCompositeUpdate || compositeKey?.size != size || compositeKey?.scale != scale {
                needsCompositeUpdate = false
                let key = NativeLibraryPosterBitmap.Key(
                    image: artwork,
                    presentation: .init(item: item, spoilerSettings: spoilerSettings, environment: environment),
                    size: size, scale: scale
                )
                if key != compositeKey || compositeSource !== artwork {
                    compositedArtwork.setMarks(NativeLibraryPosterBitmap.overlay(key: key, environment: environment)?.image)
                    compositeKey = key
                    compositeSource = artwork
                    compositeTask?.cancel()
                    compositeTask = nil
                    let itemKey = item?.stablePresentationID
                    if let cached = NativeLibraryPosterBitmap.cachedImage(source: artwork, key: key) {
                        willDisplayArtwork(artwork, in: compositedArtwork.picture)
                        compositedArtwork.picture.image = cached
                        compositeItem = itemKey
                    } else {
                        if let artwork, compositeItem != itemKey || displayedArtwork != .image,
                           abs(artwork.size.width / artwork.size.height - size.width / size.height) < 0.03 {
                            // Only when it already has the poster's shape: the image view scales to fill.
                            willDisplayArtwork(artwork, in: compositedArtwork.picture)
                            compositedArtwork.picture.image = artwork
                            compositeItem = itemKey
                        } else if compositedArtwork.picture.image == nil || compositeItem != itemKey {
                            willDisplayArtwork(nil, in: compositedArtwork.picture)
                            compositedArtwork.picture.image = NativePosterArtworkBitmap.placeholder(
                                size: size, scale: scale, clipsToArtwork: false
                            )
                            compositeItem = itemKey
                        }
                        let pending = artwork, environment = environment
                        compositeTask = Task { [weak self] in
                            let image = await NativeLibraryPosterBitmap.composite(
                                source: pending, key: key, environment: environment
                            )
                            guard !Task.isCancelled, let self, let image,
                                  self.compositeKey == key, self.compositeSource === pending else { return }
                            if let view = self.compositedArtwork?.picture {
                                self.willDisplayArtwork(pending, in: view)
                                view.image = image
                            }
                            self.compositeItem = itemKey
                            self.compositeTask = nil
                        }
                    }
                }
            }
        } else if let nativeArtwork {
            if nativeArtwork.frame != artworkFrame { nativeArtwork.frame = artworkFrame }
            nativeArtwork.layoutIfNeeded()
        }
        caption.frame = CGRect(
            x: inset, y: artworkFrame.maxY + Self.captionSpacing(captionStyle, metrics: metrics),
            width: width, height: caption.intrinsicContentSize.height
        )
        marker.frame = artworkFrame
        removalOverlay?.frame = artworkFrame
        entryFocusRegion.frame = bounds
        let plateTop = max(0, Self.focusClearance - metrics.cardInset)
        plate.frame = CGRect(x: 0, y: plateTop, width: bounds.width, height: bounds.height - plateTop)
        plate.backgroundColor = UIColor(environment.themePalette.raised.fill)
        plate.layer.cornerRadius = metrics.posterCardCornerRadius
        plate.isHidden = !framed
        sendSubviewToBack(plate)
    }

    /// Only the cell itself takes focus. On every move the focus engine would otherwise walk the
    /// views inside each cell on screen, which takes most of a frame on Apple TV.
    public override func focusItems(in rect: CGRect) -> [any UIFocusItem] { [] }

    public override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // Asked once: each answer walks up to the window.
        let isFocused = isFocused
        compositedArtwork?.setLifted(isFocused, with: coordinator)
        source.isFocused = isFocused
        updateCaption(focused: isFocused, animated: true)
        if overlayFocused != isFocused {
            overlayFocused = isFocused
            if !usesCompositedArtwork { updateOverlay() }
        }
        if isFocused, let item { DetailTransitionNavigation.preloadBackdrop(for: item) }
    }

    public func prepareForSelection() {
        guard let item, item.kind != .folder else { return }
        source.prepare(for: item)
    }

    private func setPendingRemoval(_ pending: Bool) {
        if pending {
            if removalOverlay == nil {
                let locale = environment.locale
                let view = UIHostingConfiguration {
                    WatchlistRemovalOverlay().environment(\.locale, locale)
                }.margins(.all, 0).makeContentView()
                view.isUserInteractionEnabled = false
                view.clipsToBounds = true
                addSubview(view)
                removalOverlay = view
            }
            removalOverlay?.layer.cornerRadius = source.cornerRadius
        } else {
            removalOverlay?.removeFromSuperview()
            removalOverlay = nil
        }
    }

    func requestFocus() -> Bool {
        if let onRequestFocus { return onRequestFocus() }
        guard canBecomeFocused, window != nil, let system = UIFocusSystem.focusSystem(for: self) else { return false }
        system.requestFocusUpdate(to: self)
        system.updateFocusIfNeeded()
        return isFocused
    }

    public override func prepareForReuse() {
        super.prepareForReuse()
        inputs = nil
        setPendingRemoval(false)
        stopArtworkFade()
        imageTask?.cancel()
        imageTask = nil
        compositeTask?.cancel()
        compositeTask = nil
        imageRevision = UUID()
        artworkReferences = []
        artworkDisplayIdentity = nil
        artwork = nil
        compositedArtwork?.picture.image = nil
        compositedArtwork?.setMarks(nil)
        compositedArtwork?.setLifted(false, with: nil)
        compositeKey = nil
        compositeSource = nil
        compositeItem = nil
        displayedArtwork = .empty
        needsCompositeUpdate = true
        item = nil
        isConfiguredForDisplay = false
        accessibilityElementsHidden = true
        onRequestFocus = nil
        subtitle = nil
        source.itemKey = ""
        source.isFocused = false
        source.nativeArtworkView = nil
        overlayFocused = false
        caption.setFocused(false, travel: 0, animated: false)
    }

    public func cancelArtwork() {
        inputs = nil
        stopArtworkFade()
        imageTask?.cancel()
        imageTask = nil
        if compositeTask != nil {
            compositeTask?.cancel()
            compositeTask = nil
            compositeKey = nil
        }

        if artwork == nil {
            artworkReferences = []
            artworkDisplayIdentity = nil
        }
    }

    private func willDisplayArtwork(_ image: UIImage?, in view: UIView) {
        let previous = displayedArtwork
        displayedArtwork = image == nil ? .placeholder : .image
        guard previous == .placeholder, displayedArtwork == .image else { return }
        revealSurface = view
        PosterArtworkReveal.animate(view, reduceMotion: environment.accessibilityReduceMotion)
    }

    private func stopArtworkFade() {
        revealSurface?.layer.removeAnimation(forKey: PosterArtworkReveal.animationKey)
        revealSurface = nil
    }

    private func updateCaption(focused: Bool, animated: Bool) {
        caption.isHidden = environment.plozzCardCaptionsHidden
        let metrics = environment.plozzMetrics
        let palette = environment.themePalette
        let isLeading = captionStyle == .leading
        let color = UIColor(focused ? palette.primaryText : palette.secondaryText)
        let titleColor = isLeading ? UIColor(palette.primaryText) : color
        let subtitleColor = isLeading ? UIColor(palette.secondaryText) : color
        let fonts = Self.captionFonts(captionStyle, metrics: metrics)
        let scrolls = focused && !caption.isHidden && !environment.accessibilityReduceMotion
        caption.semanticContentAttribute =
            environment.layoutDirection == .rightToLeft
            ? .forceRightToLeft : .forceLeftToRight
        if let item {
            caption.title.configure(
                text: heading ?? item.posterCaptionTitle(spoilerSettings: spoilerSettings).resolve(locale: environment.locale),
                font: fonts.title, color: titleColor, scrolls: scrolls, centersShortText: !isLeading
            )
            caption.subtitle.configure(
                text: subtitle ?? item.posterCaptionSubtitle() ?? " ",
                font: fonts.subtitle, color: subtitleColor, scrolls: scrolls, centersShortText: !isLeading
            )
        } else {
            caption.title.configurePlaceholder(
                font: .systemFont(ofSize: metrics.cardTitleFontSize, weight: .semibold),
                color: UIColor(palette.fill), widthFraction: 0.7, height: (16 * metrics.scale).rounded()
            )
            caption.subtitle.configurePlaceholder(
                font: .systemFont(ofSize: metrics.cardSubtitleFontSize),
                color: UIColor(palette.fill), widthFraction: 0.45, height: (13 * metrics.scale).rounded()
            )
        }
        caption.setFocused(
            focused, travel: compositedArtwork?.effect == .outline ? 0 : metrics.nativePosterCaptionFocusTravel,
            animated: animated && !environment.accessibilityReduceMotion)
    }

    private func updateOverlay() {
        if usesCompositedArtwork {
            overlay = nil
            needsCompositeUpdate = true
            setNeedsLayout()
            return
        }
        guard item != nil else {
            overlay = nil
            return
        }
        let metrics = environment.plozzMetrics
        let indicators = item.map {
            MediaCardPlaybackIndicators(
                item: $0, hidesStatus: spoilerSettings.shouldHideThumbnail(for: $0),
                showsProgressBar: environment.plozzShowsProgressBars, badgeInset: 8, progressHeight: metrics.progressBarHeight,
                progressHorizontalInset: 16, progressBottomInset: 16,
                artworkCornerRadius: PlozzTheme.Metrics.nativePosterArtworkCornerRadius
            )
        }

        let configuration = UIHostingConfiguration {
            NativeLibraryArtworkOverlay(
                symbol: item.map { .init(for: $0) } ?? .playback,
                hasArtwork: artwork != nil, isFolder: item?.kind == .folder,
                isFocused: isFocused, indicators: indicators,
                title: environment.plozzCardCaptionsHidden ? item.map {
                    Text(verbatim: $0.posterCaptionTitle(spoilerSettings: spoilerSettings).resolve(locale: environment.locale))
                } : nil
            )
            .clipShape(RoundedRectangle(
                cornerRadius: PlozzTheme.Metrics.nativePosterArtworkCornerRadius, style: .continuous))
            .environment(\.self, environment)
            .plozzChromeFocused(isFocused)
        }.margins(.all, 0)
        if let overlay {
            overlay.configuration = configuration
        } else {
            overlay = configuration.makeContentView()
            overlay?.isUserInteractionEnabled = false
        }
    }

    private var loadingTitle: String {
        var title = LocalizedStringResource("Loading")
        title.locale = environment.locale
        return String(localized: title) // l10n:content — UIKit accessibility boundary; computed from the current environment locale
    }

    private static let placeholder = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 3)).image {
        UIColor.darkGray.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 2, height: 3))
    }

    private static let focusClearance = PlozzTheme.Spacing.large
}

struct NativeLibraryArtworkOverlay: View {
    let symbol: MediaArtworkPlaceholder.Symbol
    let hasArtwork: Bool
    let isFolder: Bool
    let isFocused: Bool
    let indicators: MediaCardPlaybackIndicators?
    let title: Text?
    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        ZStack {
            if isFolder && !hasArtwork {
                FolderPlaceholderArtwork(
                    foreground: .primary, background: Color.primary.opacity(0.08),
                    isFocused: isFocused, iconSize: PosterCardPresentation.folderIconSize(for: .poster),
                    title: title
                )
            } else if !hasArtwork {
                MediaArtworkPlaceholder(
                    tint: .secondary, symbol: symbol,
                    cornerRadius: PlozzTheme.Metrics.posterArtCornerRadius,
                    title: title, titleFont: .system(size: metrics.cardTitleFontSize, weight: .semibold)
                )
            }
            indicators
        }
    }
}

extension MediaItem {
    func posterCaptionTitle(spoilerSettings: SpoilerSettings) -> NativePosterText {
        if kind == .episode, let parentTitle, !parentTitle.isEmpty { return .content(parentTitle) }
        if spoilerSettings.shouldHideText(for: self) { return .localized(spoilerSettings.maskedTitle(for: self)) }
        return .content(title)
    }
}
#endif
