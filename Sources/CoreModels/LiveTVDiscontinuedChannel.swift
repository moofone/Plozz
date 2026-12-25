import Foundation

/// Detects explicit permanent-discontinuation notices carried in EPG programmes,
/// channel names, or M3U stream lines across providers and languages.
///
/// Intentionally narrow: temporary off-air messages (`Sendepause`, `End of Transmission`,
/// `Off Air`, `SIGN OFF`, `No Broadcasting`) and missing-metadata fillers (`To Be Announced`,
/// `Unknown show`, `No information`, `Informação Não Disponibilizada Pelo Canal`) are
/// never treated as discontinued channels.
public enum LiveTVDiscontinuedChannel {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let trimCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ".!?:;-–—[]()"))

    /// Exact folded titles that unambiguously state the channel itself is no longer available.
    private static let exactTitles: Set<String> = [
        "channel no longer available",
        "this channel is no longer available",
        "channel is no longer available",
        "channel not available",
        "channel unavailable",
        "channel discontinued",
        "channel closed",
        "station no longer available",
        "chaine non disponible",
        "chaine indisponible",
        "cette chaine n'est plus disponible",
        "cette chaine ne fait plus partie des offres",
        "chaine supprimee",
        "canal non disponible",
        "la chaine n'est plus disponible",
        "canal no disponible",
        "este canal ya no esta disponible",
        "canal cerrado",
        "canal indisponivel",
        "canal nao disponivel",
        "canal encerrado",
        "canal descontinuado",
        "sender nicht mehr verfugbar",
        "kanal nicht mehr verfugbar",
        "sendebetrieb eingestellt",
        "canale non piu disponibile",
        "canale chiuso",
        "zender niet meer beschikbaar",
        "kanaal niet meer beschikbaar",
        "zender gestopt",
        "канал закрыт",
        "канал больше не доступен",
    ]

    /// Substring phrases that explicitly declare permanent closure/discontinuation of a channel
    /// even when paired with a date or channel name (e.g. `Channel Closed On 11 Nov`,
    /// `Конный мир (прекратил вещание 01.04.2026)`).
    private static let titleSubstrings: [String] = [
        "channel no longer available",
        "channel is no longer available",
        "channel closed",
        "channel discontinued",
        "channel has ceased",
        "ceased broadcasting",
        "cette chaine ne fait plus partie des offres",
        "cette chaine n'est plus disponible",
        "la chaine n'est plus disponible",
        "este canal ya no esta disponible",
        "dejo de emitir",
        "sendebetrieb eingestellt",
        "sender nicht mehr verfugbar",
        "kanal nicht mehr verfugbar",
        "canale non piu disponibile",
        "zender niet meer beschikbaar",
        "kanaal niet meer beschikbaar",
        "прекратил вещание",
        "канал закрыт",
        "канал больше не доступен",
    ]

    /// Explicit permanent-discontinuation phrases in programme descriptions.
    private static let descriptionSubstrings: [String] = [
        "channel is no longer available",
        "channel no longer available",
        "station is no longer available",
        "cette chaine n'est plus disponible",
        "la chaine n'est plus disponible",
        "cette chaine ne fait plus partie des offres",
        "este canal ya no esta disponible",
        "sendebetrieb eingestellt",
        "sender nicht mehr verfugbar",
        "canale non piu disponibile",
        "zender niet meer beschikbaar",
        "прекратил вещание",
    ]

    /// Pure-ASCII lowercase 4+ byte stems that cover every Latin phrase in `exactTitles`,
    /// `titleSubstrings`, and `descriptionSubstrings`. A zero-allocation UTF-8 scan rejects
    /// ~99.9% of regular titles/descriptions without touching Foundation string folding.
    private static let asciiSignalStems: [[UInt8]] = [
        Array("avail".utf8),
        Array("dispo".utf8),
        Array("clos".utf8),
        Array("discont".utf8),
        Array("descont".utf8),
        Array("ceas".utf8),
        Array("supprim".utf8),
        Array("offres".utf8),
        Array("cerrad".utf8),
        Array("encerr".utf8),
        Array("emitir".utf8),
        Array("verf".utf8),
        Array("eingestellt".utf8),
        Array("chiuso".utf8),
        Array("beschik".utf8),
        Array("gestopt".utf8),
    ]

    /// Returns `true` when an EPG programme's title or description explicitly reports that
    /// the channel itself has been permanently discontinued or is no longer available.
    public static func isDiscontinuedProgramme(title: String, description: String? = nil) -> Bool {
        if mayContainDiscontinuedSignal(title) {
            let foldedTitle = normalize(title)
            if !foldedTitle.isEmpty {
                if exactTitles.contains(foldedTitle) { return true }
                if titleSubstrings.contains(where: foldedTitle.contains) { return true }
            }
        }
        if let description, !description.isEmpty, mayContainDiscontinuedSignal(description) {
            let foldedDescription = normalize(description)
            if descriptionSubstrings.contains(where: foldedDescription.contains) { return true }
        }
        return false
    }

    /// Returns `true` when a raw channel name itself is a discontinuation notice
    /// (e.g. `"Channel No Longer Available"` or `"CA: Channel No Longer Available"`).
    public static func isDiscontinuedChannelName(_ name: String) -> Bool {
        guard mayContainDiscontinuedSignal(name) else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if isDiscontinuedNoticeText(trimmed) { return true }
        let stripped = IPTVChannelName.split(trimmed).name
        if stripped != trimmed, isDiscontinuedNoticeText(stripped) { return true }
        return false
    }

    /// Returns `true` when a standalone text string (such as an unbracketed M3U stream line
    /// or a stripped channel name) is an explicit discontinuation notice.
    public static func isDiscontinuedNoticeText(_ text: String) -> Bool {
        guard mayContainDiscontinuedSignal(text) else { return false }
        let folded = normalize(text)
        guard !folded.isEmpty else { return false }
        if exactTitles.contains(folded) { return true }
        return titleSubstrings.contains(where: folded.contains)
    }

    /// Fast zero-allocation UTF-8 pre-filter. Returns `true` if `text` contains any
    /// case-insensitive ASCII stem from `asciiSignalStems` or any Cyrillic UTF-8 lead byte.
    private static func mayContainDiscontinuedSignal(_ text: String) -> Bool {
        guard text.utf8.count >= 4 else { return false }
        return text.utf8.withContiguousStorageIfAvailable(bufferMayContainSignal)
            ?? Array(text.utf8).withUnsafeBufferPointer(bufferMayContainSignal)
    }

    private static func bufferMayContainSignal(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let count = bytes.count
        var index = 0
        while index < count {
            let raw = bytes[index]
            // Cyrillic UTF-8 two-byte lead bytes (U+0400...U+04FF).
            if raw == 0xD0 || raw == 0xD1 { return true }
            let lower = (raw >= 0x41 && raw <= 0x5A) ? (raw | 0x20) : raw
            // Quick first-byte dispatch to avoid scanning all stems at every offset.
            switch lower {
            case 0x61: // 'a': avail
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[0]) { return true }
            case 0x62: // 'b': beschik
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[14]) { return true }
            case 0x63: // 'c': clos, ceas, cerrad, chiuso
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[2])
                    || matchesASCII(bytes, at: index, stem: asciiSignalStems[5])
                    || matchesASCII(bytes, at: index, stem: asciiSignalStems[8])
                    || matchesASCII(bytes, at: index, stem: asciiSignalStems[13]) { return true }
            case 0x64: // 'd': dispo, discont, descont
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[1])
                    || matchesASCII(bytes, at: index, stem: asciiSignalStems[3])
                    || matchesASCII(bytes, at: index, stem: asciiSignalStems[4]) { return true }
            case 0x65: // 'e': encerr, emitir, eingestellt
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[9])
                    || matchesASCII(bytes, at: index, stem: asciiSignalStems[10])
                    || matchesASCII(bytes, at: index, stem: asciiSignalStems[12]) { return true }
            case 0x67: // 'g': gestopt
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[15]) { return true }
            case 0x6F: // 'o': offres
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[7]) { return true }
            case 0x73: // 's': supprim
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[6]) { return true }
            case 0x76: // 'v': verf
                if matchesASCII(bytes, at: index, stem: asciiSignalStems[11]) { return true }
            default:
                break
            }
            index += 1
        }
        return false
    }

    @inline(__always)
    private static func matchesASCII(
        _ bytes: UnsafeBufferPointer<UInt8>, at offset: Int, stem: [UInt8]
    ) -> Bool {
        let length = stem.count
        guard offset + length <= bytes.count else { return false }
        var i = 1
        while i < length {
            let b = bytes[offset + i]
            let lower = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
            if lower != stem[i] { return false }
            i += 1
        }
        return true
    }

    private static func normalize(_ text: String) -> String {
        let folded = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posixLocale)
        let stripped = folded.trimmingCharacters(in: trimCharacters)
        return stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "closed caption", with: "caption") // `CHANNEL CLOSED CAPTIONS` is a subtitled feed.
    }
}
