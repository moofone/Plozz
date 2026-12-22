#if os(tvOS)
import Foundation

/// For presentation boundaries that need the final string (layout measurement, joining fragments, or UIKit).
enum LiveTVDisplayText {
    static func resolve(_ resource: LocalizedStringResource, locale: Locale) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource) // l10n:content — final presentation String in the active locale
    }
}
#endif
