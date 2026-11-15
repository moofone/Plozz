import CoreModels
import Foundation

/// Where a provider's category belongs and what it is called there.
///
/// Providers file categories under a prefix: `UK| SPORTS`, `AR| NEWS`,
/// `4K| RELAX`. The prefix becomes the group and the rest the title, so a list
/// of several hundred categories can be shown as a short list of groups.
public struct LiveTVCategoryLabels: Equatable, Sendable {
    public enum Group: Hashable, Sendable {
        /// A `LiveTVRegionMetadata` country code.
        case country(String)
        /// A `LiveTVRegionMetadata` language code, for a prefix that names a language (`AR` as Arabic).
        case language(String)
        /// A broad region that is not a country, such as `africa`.
        case region(String)
        case ultraHD
        /// No prefix, or one with no supported meaning.
        case other
    }

    public let group: Group
    /// The category's name within its group, or `nil` when the prefix was all it said.
    public let title: String?

    public init(name: String, geography: LiveTVLineupGeography = .none) {
        self.init(LiveTVChannelNameInterpretation(name), geography: geography)
    }

    init(_ name: LiveTVChannelNameInterpretation, geography: LiveTVLineupGeography) {
        var group = Group.other
        var prefixIsShown = false
        for annotation in name.annotations where name.isPrefix(annotation) {
            switch annotation.kind {
            case .countryHint(let country):
                group = .country(country)
            case .geographicGroupHint(let region):
                group = .region(region)
            case .qualityClaim("4K"), .qualityClaim("UHD"):
                group = .ultraHD
            case .ambiguousGeography(let country, let language):
                switch geography.meaning(country: country, language: language) {
                case .country(let country):
                    group = .country(country)
                // Latin is no broadcaster's language: providers write `LA` for Latin America.
                case .language("la"):
                    group = .region("latin-america")
                case .language(let language):
                    group = .language(language)
                case nil:
                    // `AM| ARMENIA` names its own country.
                    if LiveTVRegionMetadata.knownCountry(name.nameWithoutGeography) == country {
                        group = .country(country)
                    } else {
                        prefixIsShown = true
                    }
                }
            default:
                continue
            }
            break
        }
        self.group = group
        let title = prefixIsShown ? name.displayName : name.nameWithoutGeography
        // A category that only repeats its prefix (`UK| UK`) has no title of its own.
        self.title = title == name.raw && group != .other ? nil : title
    }
}

extension LiveTVChannelNameInterpretation {
    /// Whether `annotation` is the delimited prefix, not a trailing label.
    func isPrefix(_ annotation: Annotation) -> Bool {
        if case .ambiguousGeography = annotation.kind { return true }
        guard let last = raw[annotation.range].last else { return false }
        return "|│┃:".contains(last)
    }
}
