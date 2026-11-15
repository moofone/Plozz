#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import SwiftUI
import UIKit

/// One cached logo and backing treatment for channel guides and live playback.
public struct ChannelLogoArtwork: View {
    private let name: String
    private let logoURL: URL?
    private let size: CGSize
    private let cornerRadius: CGFloat
    private let artworkInset: CGFloat
    private let plozzChannelID: String?
    private let plozzChannelMood: LibraryChannelArtworkMood?
    private let alternateLogo: (@Sendable () async -> URL?)?
    @State private var loaded: LoadedLogo?
    /// Steers the plate: light themes default to light backing, dark to dark.
    @Environment(\.themePalette) private var palette

    public init(
        name: String,
        logoURL: URL?,
        size: CGSize,
        cornerRadius: CGFloat,
        artworkInset: CGFloat? = nil,
        plozzChannelID: String? = nil,
        plozzChannelMood: LibraryChannelArtworkMood? = nil,
        alternateLogo: (@Sendable () async -> URL?)? = nil
    ) {
        self.name = name
        self.logoURL = logoURL
        self.size = size
        self.cornerRadius = cornerRadius
        self.artworkInset = artworkInset ?? size.height * 20 / 128
        self.plozzChannelID = plozzChannelID
        self.plozzChannelMood = plozzChannelMood
        self.alternateLogo = alternateLogo
    }

    /// What the loaded artwork was loaded for. A reused row must not show the previous channel's logo.
    private var request: Request { Request(name: name, logoURL: logoURL) }

    private struct Request: Hashable {
        let name: String
        let logoURL: URL?
        var memoKey: NSString { "\(name)\u{1F}\(logoURL?.absoluteString ?? "")" as NSString }
    }

    /// The alternate each recent channel resolved to, so a recycled row does not ask again.
    private static let alternates: NSCache<NSString, NSURL> = {
        let cache = NSCache<NSString, NSURL>()
        cache.countLimit = 2_000
        return cache
    }()

    private var current: LoadedLogo? {
        if let loaded, loaded.request == request { return loaded }
        // A warmed logo, the channel's own or its remembered alternate, draws on the first frame.
        for url in [logoURL, Self.alternates.object(forKey: request.memoKey) as URL?] {
            if let url, let cached = HeroLogoMemo.value(for: HeroLogoMemo.key(for: [.remote(url)])) {
                return LoadedLogo(request: request, processed: cached)
            }
        }
        return nil
    }

    public var body: some View {
        Group {
            if plozzChannelID != nil, logoURL == nil {
                PlozzChannelWordmark(
                    name: name, mood: plozzChannelMood ?? .neutral,
                    size: size, cornerRadius: cornerRadius
                )
            } else {
                ChannelLogoPlateContent(
                    name: name, image: current?.image,
                    plate: ChannelLogoPlate(tone: current?.tone, prefersLight: palette.isLight),
                    size: size, cornerRadius: cornerRadius, artworkInset: artworkInset,
                    rendersInkLight: ChannelLogoPlate.rendersInkLight(current?.tone, prefersLight: palette.isLight),
                    isTile: ChannelLogoPlate.showsAsTile(current?.tone)
                )
            }
        }
        .task(id: request) {
            let request = request
            let processed = await Self.firstArtwork(primary: request.logoURL, alternate: alternateLogo) { url in
                let processed = await Self.processedLogo(url)
                if processed != nil, url != request.logoURL {
                    Self.alternates.setObject(url as NSURL, forKey: request.memoKey)
                }
                return processed
            }
            guard !Task.isCancelled else { return }
            loaded = processed.map { LoadedLogo(request: request, processed: $0) }
        }
        .accessibilityHidden(true)
    }

    /// The channel's own artwork, else its alternate. The alternate is resolved
    /// only when the channel has no artwork or it cannot be loaded, and never
    /// after cancellation.
    static func firstArtwork<Artwork>(
        primary: URL?,
        alternate: (@Sendable () async -> URL?)?,
        load: (URL) async -> Artwork?
    ) async -> Artwork? {
        if let primary, let artwork = await load(primary) { return artwork }
        guard !Task.isCancelled, let url = await alternate?(), url != primary, !Task.isCancelled else { return nil }
        return await load(url)
    }

    private static func processedLogo(_ url: URL) async -> ProcessedLogo? {
        guard let prepared = await HeroLogoPipeline.shared.preparedLogo(for: .remote(url)) else { return nil }
        let processed = HeroLogoAnalysis.analyze(prepared, backgroundSample: nil)
        HeroLogoMemo.store(processed, for: HeroLogoMemo.key(for: [.remote(url)]))
        return processed
    }

    private struct LoadedLogo {
        let request: Request
        let image: UIImage
        let tone: ResolvedLogoTone?

        init(request: Request, processed: ProcessedLogo) {
            self.request = request
            image = processed.image
            tone = processed.tone
        }
    }
}

struct ChannelLogoPlate: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    /// - Parameter prefersLight: the theme's side.
    ///   - Dark themes always get dark backing. A logo whose own solid
    ///     background is light is backed dark anyway, and dark-only ink is
    ///     drawn light over it (see `rendersInkLight`) rather than handed a
    ///     white plate that glares out of a dark guide.
    ///   - Light themes get light backing unless the ink is predominantly pale,
    ///     where white would swallow it.
    init(tone: ResolvedLogoTone?, prefersLight: Bool = false) {
        if let original = tone?.backgroundPlate,
           prefersLight || original.luminance < Self.lightPlateLuminance {
            red = original.red
            green = original.green
            blue = original.blue
            return
        }

        // Brand tint stays secondary to contrast.
        let usesLightBacking = Self.usesLightBacking(tone, prefersLight: prefersLight)
        let base = usesLightBacking
            ? (red: 1.0, green: 1.0, blue: 1.0)
            : (red: 0.14, green: 0.15, blue: 0.17)
        let ink = (red: tone?.red ?? 0, green: tone?.green ?? 0, blue: tone?.blue ?? 0)
        let chroma = max(ink.red, ink.green, ink.blue) - min(ink.red, ink.green, ink.blue)
        let tint = chroma > 0.12 ? (usesLightBacking ? 0.08 : 0.12) : 0
        let mean = (ink.red + ink.green + ink.blue) / 3
        let muted = (
            red: mean + (ink.red - mean) * 0.45,
            green: mean + (ink.green - mean) * 0.45,
            blue: mean + (ink.blue - mean) * 0.45
        )
        red = max(usesLightBacking ? 0 : base.red, base.red + (muted.red - base.red) * tint)
        green = max(usesLightBacking ? 0 : base.green, base.green + (muted.green - base.green) * tint)
        blue = max(usesLightBacking ? 0 : base.blue, base.blue + (muted.blue - base.blue) * tint)
    }

    static func usesLightBacking(_ tone: ResolvedLogoTone?, prefersLight: Bool) -> Bool {
        guard prefersLight else { return false }
        guard let tone else { return true }
        let paleInk = tone.luminance > 0.70 || tone.brightInk > 0.25
        return !paleInk
    }

    /// Dark ink on a dark theme's plate is redrawn light so it stays legible.
    /// Only ink that would genuinely vanish: near-black AND colourless, with no
    /// bright detail. Deep brand colours — navy, maroon, purple — are dark too,
    /// but recolouring them loses the brand for no gain in legibility.
    ///
    /// Never a logo that still carries its own box (high coverage): recolouring
    /// that would paint the whole box white. Such a logo keeps its own look,
    /// as a tile on the dark plate.
    static func rendersInkLight(_ tone: ResolvedLogoTone?, prefersLight: Bool) -> Bool {
        guard !prefersLight, let tone else { return false }
        if let original = tone.backgroundPlate, original.luminance < lightPlateLuminance { return false }
        let chroma = max(tone.red, tone.green, tone.blue) - min(tone.red, tone.green, tone.blue)
        return tone.coverage < 0.85 && tone.brightInk < 0.04
            && tone.luminance < 0.18 && chroma < 0.08
    }

    private static let lightPlateLuminance = 0.55

    /// A logo that fills its own box — square channel art, a badge on a solid
    /// card — rather than ink on transparency. The same coverage line the logo
    /// analysis draws between a boxed and a cut-out logo.
    static func showsAsTile(_ tone: ResolvedLogoTone?) -> Bool {
        (tone?.coverage ?? 0) >= 0.85
    }

    var color: Color { Color(red: red, green: green, blue: blue) }
    var isLight: Bool { 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.55 }
}

struct ChannelLogoPlateContent: View {
    let name: String
    let image: UIImage?
    let plate: ChannelLogoPlate
    let size: CGSize
    let cornerRadius: CGFloat
    let artworkInset: CGFloat
    var rendersInkLight = false
    /// Boxed logos fill more of the plate; playback preserves their source corners.
    var isTile = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.channelLogoPreservesSourceCorners) private var preservesSourceCorners

    /// A tile hugs the plate more closely than ink does.
    private var inset: CGFloat {
        isTile ? min(artworkInset, max(4, size.height * 8 / 128)) : artworkInset
    }

    /// Proportional to the tile itself, not concentric with the plate: a square
    /// tile sits well inside a wide plate, so its corners don't nest in the
    /// plate's, and the concentric remainder (a few points) barely read as round.
    private var tileCornerRadius: CGFloat {
        preservesSourceCorners ? 0 : max(4, (size.height - inset * 2) * 0.08)
    }

    var body: some View {
        ZStack {
            if let image {
                if rendersInkLight {
                    Image(uiImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.white.opacity(0.92))
                } else if isTile {
                    Image(uiImage: image)
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: tileCornerRadius, style: .continuous))
                } else {
                    Image(uiImage: image)
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                Text(name)
                    .font(.system(size: size.height * 0.22, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(plate.isLight ? Color.black : Color.white)
            }
        }
        .frame(
            width: max(1, size.width - inset * 2),
            height: max(1, size.height - inset * 2)
        )
        .frame(width: size.width, height: size.height)
        .background(plate.color)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    (plate.isLight ? Color.black : Color.white)
                        .opacity(contrast == .increased ? 0.4 : 0.14),
                    lineWidth: contrast == .increased ? 2 : 1
                )
                .allowsHitTesting(false)
        }
    }
}

private struct ChannelLogoPreservesSourceCornersKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// Live playback keeps boxed source logos unrounded without changing guide-page tiles.
    var channelLogoPreservesSourceCorners: Bool {
        get { self[ChannelLogoPreservesSourceCornersKey.self] }
        set { self[ChannelLogoPreservesSourceCornersKey.self] = newValue }
    }
}
#endif
