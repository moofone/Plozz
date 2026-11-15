import CoreModels
import Foundation

/// A provider's channel or category name, read conservatively.
///
/// Provider names mix a station name with geography, quality claims, labels
/// and decoration. This keeps the original text, marks only annotations it can
/// support in a bounded position (a delimited prefix, matched edge wrappers, a
/// trailing run), and leaves everything else visible. It performs no I/O and
/// changes no identity, visibility or playback choice.
public struct LiveTVChannelNameInterpretation: Equatable, Sendable {
    /// Bumped whenever a rule changes, so derived caches can be recomputed.
    public static let ruleSetVersion = 2

    public enum Kind: Equatable, Sendable {
        /// Matched repeated wrappers such as `## … ##`; not proof of a divider row.
        case decoration
        /// A broad provider quality label (`SD`, `HD`, `FHD`, `UHD`, `4K`, `8K`); not dimensions.
        case qualityClaim(String)
        /// A claimed vertical line count and scan type, as in `1080i`; no width is implied.
        case scanClaim(lines: Int, interlaced: Bool)
        /// A claimed frame rate with the precision the provider wrote.
        case frameRateClaim(String)
        /// A claimed codec, as the shared lowercase codec token.
        case codecClaim(String)
        /// A claimed dynamic range (`HDR`, `HDR10`, `HDR10+`, `HLG`, `DOLBY VISION`).
        case dynamicRangeClaim(String)
        /// An opaque provider feed label such as `RAW`; says nothing about the video.
        case feedLabel(String)
        /// A prefix that names a country and nothing else, normalized by `LiveTVRegionMetadata`.
        case countryHint(String)
        /// A prefix naming a broad region that is not a country.
        case geographicGroupHint(String)
        /// A prefix that could be a country or a language. It stays visible.
        case ambiguousGeography(country: String, language: String)
        /// A recognised token with no single supported meaning, such as `3840p`. It stays visible.
        case unresolved
    }

    public struct Annotation: Equatable, Sendable {
        public let kind: Kind
        /// The annotation's place in ``raw``.
        public let range: Range<String.Index>
        /// Whether the display name omits this text.
        public let isRemovedFromDisplay: Bool
    }

    /// The provider's text, unchanged.
    public let raw: String
    /// ``raw`` without supported annotations, in its original case and spelling.
    public let displayName: String
    public let annotations: [Annotation]
    /// The name looks like a section banner. A signal only: the row stays an ordinary channel.
    public let isDividerCandidate: Bool

    public func token(_ annotation: Annotation) -> Substring { raw[annotation.range] }

    public init(_ raw: String) {
        self.raw = raw
        var parser = Parser(raw)
        parser.run()
        annotations = parser.annotations.sorted { $0.range.lowerBound < $1.range.lowerBound }
        isDividerCandidate = parser.isDividerCandidate
        displayName = Self.display(raw, removing: annotations.filter(\.isRemovedFromDisplay).map(\.range))
    }

    /// ``displayName`` without a prefix that names a country or a language. The
    /// prefix is geography either way, and the channel's category still carries it.
    public var nameWithoutGeography: String {
        var removed = annotations.filter(\.isRemovedFromDisplay).map(\.range)
        for annotation in annotations {
            guard case .ambiguousGeography = annotation.kind else { continue }
            let rest = raw[annotation.range.upperBound...].drop { $0.isWhitespace }
            guard let delimiter = rest.first, "|│┃:".contains(delimiter) else { continue }
            removed.append(annotation.range.lowerBound..<raw.index(after: rest.startIndex))
        }
        return Self.display(raw, removing: removed.sorted { $0.lowerBound < $1.lowerBound })
    }

    /// Cuts `removed` from `raw`, closing only the gaps the cuts open.
    private static func display(_ raw: String, removing removed: [Range<String.Index>]) -> String {
        var pieces: [Substring] = []
        var cursor = raw.startIndex
        for range in removed where range.lowerBound >= cursor {
            pieces.append(raw[cursor..<range.lowerBound])
            cursor = range.upperBound
        }
        pieces.append(raw[cursor...])
        let name = pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return name.isEmpty ? raw : name
    }
}

private struct Parser {
    typealias Kind = LiveTVChannelNameInterpretation.Kind
    typealias Annotation = LiveTVChannelNameInterpretation.Annotation

    /// Longer names are left uninterpreted rather than scanned.
    static let maximumLength = 512
    static let maximumTokens = 64

    let raw: String
    /// The part of ``raw`` still read as the name.
    var body: Range<String.Index>
    var annotations: [Annotation] = []
    var isDividerCandidate = false

    init(_ raw: String) {
        self.raw = raw
        body = raw.startIndex..<raw.endIndex
    }

    mutating func run() {
        guard raw.utf16.count <= Self.maximumLength else { return }
        let wrapped = takeWrappers()
        takePrefix()
        if !wrapped { takeWrappers() }
        takeTrailingAnnotations()
    }

    private mutating func add(_ kind: Kind, _ range: Range<String.Index>, removed: Bool = true) {
        annotations.append(Annotation(kind: kind, range: range, isRemovedFromDisplay: removed))
    }

    private mutating func trimBody() {
        while body.lowerBound < body.upperBound, raw[body.lowerBound].isWhitespace {
            body = raw.index(after: body.lowerBound)..<body.upperBound
        }
        while body.lowerBound < body.upperBound, raw[raw.index(before: body.upperBound)].isWhitespace {
            body = body.lowerBound..<raw.index(before: body.upperBound)
        }
    }

    // MARK: Edge wrappers

    /// One repeated mark at both edges, as in `## NAME ##` or `★ NAME ★`.
    /// ASCII marks must repeat; a lone `-` or `*` is ordinary punctuation.
    @discardableResult
    private mutating func takeWrappers() -> Bool {
        trimBody()
        guard let mark = raw[body].first, Self.isWrapperMark(mark) else { return false }
        let text = raw[body]
        let leading = text.prefix { $0 == mark }
        let trailing = text.reversed().prefix { $0 == mark }.count
        let minimum = mark.isASCII ? 2 : 1
        guard leading.count >= minimum, trailing >= minimum, leading.count + trailing < text.count else { return false }
        let tail = raw.index(body.upperBound, offsetBy: -trailing)
        add(.decoration, body.lowerBound..<leading.endIndex)
        add(.decoration, tail..<body.upperBound)
        isDividerCandidate = isDividerCandidate || (leading.count >= 3 && trailing >= 3)
        body = leading.endIndex..<tail
        return true
    }

    private static func isWrapperMark(_ character: Character) -> Bool {
        if "#*=".contains(character) { return true }
        guard !character.isASCII, character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return false }
        return scalar.properties.generalCategory == .otherSymbol && !scalar.properties.isEmojiPresentation
    }

    // MARK: Delimited prefix

    /// `UK|`, `US:` or `4K|`: one short token before a delimiter.
    private mutating func takePrefix() {
        trimBody()
        let text = raw[body]
        guard let delimiter = text.firstIndex(where: { "|│┃:".contains($0) }) else { return }
        let label = text[..<delimiter]
        let token = label.trimmingCharacters(in: .whitespaces)
        guard (2...6).contains(token.count), token.allSatisfy({ $0.isLetter || $0.isNumber }),
              text.index(after: delimiter) < text.endIndex,
              !text[text.index(after: delimiter)...].allSatisfy(\.isWhitespace) else { return }
        let range = body.lowerBound..<raw.index(after: delimiter)
        let form = LiveTVGuideMatcher.compatibilityFolded(token).uppercased()
        guard !Self.wordPrefixes.contains(form) else { return }
        if Self.qualities.contains(form) {
            add(.qualityClaim(form), range)
        } else if let group = Self.geographicGroups[form] {
            add(.geographicGroupHint(group), range)
        } else if let country = LiveTVRegionMetadata.knownCountry(form) {
            if let language = LiveTVRegionMetadata.knownLanguage(form), !Self.countryOnlyPrefixes.contains(form) {
                add(.ambiguousGeography(country: country, language: language), label.startIndex..<label.endIndex, removed: false)
                return
            }
            add(.countryHint(country), range)
        } else {
            return
        }
        body = range.upperBound..<body.upperBound
    }

    /// Prefixes that providers use for the country although a language shares the code.
    private static let countryOnlyPrefixes: Set<String> = ["UK", "US", "USA", "GB"]
    /// Region codes that providers also write as ordinary words or brands (`TV: …`, `FM: …`).
    private static let wordPrefixes: Set<String> = ["TV", "FM", "AM", "PM", "BT", "ME", "MS", "CC", "CD", "IO", "MC", "TG", "NR"]
    private static let geographicGroups = ["AFR": "africa", "AFRICA": "africa", "ASIA": "asia"]

    // MARK: Trailing annotations

    private mutating func takeTrailingAnnotations() {
        trimBody()
        var tokens: [Range<String.Index>] = []
        var start: String.Index?
        for index in raw[body].indices {
            if raw[index].isWhitespace {
                if let begin = start { tokens.append(begin..<index) }
                start = nil
            } else if start == nil {
                start = index
            }
        }
        if let begin = start { tokens.append(begin..<body.upperBound) }
        guard tokens.count <= Self.maximumTokens else { return }

        // The first token is always the name: `HD` alone, or `4K Ultra Nature`.
        var index = tokens.count - 1
        while index >= 1 {
            let range = tokens[index]
            let form = Self.form(raw[range])
            if index >= 2, let phrase = Self.phrase(Self.form(raw[tokens[index - 1]]), form) {
                add(phrase, tokens[index - 1].lowerBound..<range.upperBound)
                index -= 2
                continue
            }
            let parts = form.split(separator: "/", omittingEmptySubsequences: false).map { Self.claims(String($0)) }
            guard !parts.isEmpty, !parts.contains(where: { $0 == nil }) else {
                // A lone symbol (`◉`, `☼`) or a superscript word (`ⱽᴵᴾ`) the provider hung on the name.
                if raw[range].count == 1, let mark = raw[range].first, !mark.isASCII, Self.isWrapperMark(mark) {
                    add(.decoration, range)
                } else if Self.isSuperscriptWord(raw[range]) {
                    add(.feedLabel(form), range)
                } else {
                    break
                }
                index -= 1
                continue
            }
            let kinds = parts.flatMap { $0 ?? [] }
            // One unsupported part keeps the whole token visible: `HD/3840P`.
            if kinds.contains(.unresolved) {
                add(.unresolved, range, removed: false)
            } else {
                kinds.forEach { add($0, range) }
            }
            index -= 1
        }
    }

    /// Modifier letters only, optionally in superscript brackets: `ⱽᴵᴾ`, `⁽ᴮᴷ⁾`.
    /// Superscript digits are excluded, so a timeshift (`⁺¹`) stays part of the name.
    private static func isSuperscriptWord(_ token: Substring) -> Bool {
        let scalars = token.unicodeScalars
        return scalars.contains { $0.properties.generalCategory == .modifierLetter }
            && scalars.allSatisfy { $0.properties.generalCategory == .modifierLetter || $0 == "\u{207D}" || $0 == "\u{207E}" }
    }

    /// The token as compared: compatibility-folded, upper case, without one pair of brackets.
    private static func form(_ token: Substring) -> String {
        var form = LiveTVGuideMatcher.compatibilityFolded(String(token)).uppercased()
        if form.count > 2, let first = form.first, let last = form.last,
           (first == "(" && last == ")") || (first == "[" && last == "]") {
            form = String(form.dropFirst().dropLast())
        }
        return form
    }

    private static func phrase(_ first: String, _ second: String) -> Kind? {
        switch (first, second) {
        case ("FULL", "HD"): .qualityClaim("FHD")
        case ("DOLBY", "VISION"): .dynamicRangeClaim("DOLBY VISION")
        case (_, "FPS"): frameRate(first).map(Kind.frameRateClaim)
        default: nil
        }
    }

    private static let qualities: Set<String> = ["SD", "HD", "FHD", "UHD", "4K", "8K"]
    private static let codecs = [
        "HEVC": "hevc", "H.265": "hevc", "H265": "hevc", "X265": "hevc",
        "AVC": "h264", "H.264": "h264", "H264": "h264", "X264": "h264", "AV1": "av1"
    ]
    private static let dynamicRanges: Set<String> = ["HDR", "HDR10", "HDR10+", "HLG"]
    private static let scanLines: Set<Int> = [480, 576, 720, 1080, 2160]

    /// The claims one slash-separated part makes, or `nil` when it is ordinary text.
    private static func claims(_ part: String) -> [Kind]? {
        if qualities.contains(part) { return [.qualityClaim(part)] }
        if let codec = codecs[part] { return [.codecClaim(codec)] }
        if dynamicRanges.contains(part) { return [.dynamicRangeClaim(part)] }
        if part == "RAW" { return [.feedLabel(part)] }
        if part == "2K" || part == "DV" { return [.unresolved] }
        if part.hasSuffix("FPS") { return frameRate(String(part.dropLast(3))).map { [.frameRateClaim($0)] } }
        // `1080i`, `1080p50`, and the ambiguous `3840p`.
        let digits = part.prefix(while: \.isNumber)
        guard (3...4).contains(digits.count), let lines = Int(digits),
              let scan = part.dropFirst(digits.count).first, scan == "P" || scan == "I" else { return nil }
        let rate = String(part.dropFirst(digits.count + 1))
        guard scanLines.contains(lines) else { return rate.isEmpty ? [.unresolved] : nil }
        let claim = Kind.scanClaim(lines: lines, interlaced: scan == "I")
        if rate.isEmpty { return [claim] }
        return frameRate(rate).map { [claim, .frameRateClaim($0)] }
    }

    /// `60`, `59.94`: two or three digits with an optional fraction, kept as written.
    private static func frameRate(_ text: String) -> String? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), (2...3).contains(parts[0].count), parts[0].allSatisfy(\.isNumber),
              parts.count == 1 || ((1...3).contains(parts[1].count) && parts[1].allSatisfy(\.isNumber))
        else { return nil }
        return text
    }
}
