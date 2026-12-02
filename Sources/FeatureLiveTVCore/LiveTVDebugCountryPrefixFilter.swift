import Foundation

/// TEMPORARY design-test aid (Debug builds only): limits the guide to channels whose
/// provider name or group starts with one of the given country prefixes, e.g. `CA|`.
/// Enabled with the launch argument `-PlozzLiveTVDebugCountryPrefixes CA,US`.
/// Release builds always match every channel.
enum LiveTVDebugCountryPrefixFilter {
    static var prefixes: [String] {
        #if DEBUG
        let raw = UserDefaults.standard.string(forKey: "PlozzLiveTVDebugCountryPrefixes") ?? ""
        return raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { !$0.isEmpty }
        #else
        return []
        #endif
    }

    static func matches(_ channel: LiveTVPrototypeChannel, prefixes: [String]) -> Bool {
        guard !prefixes.isEmpty else { return true }
        return ([channel.name] + channel.categories).contains { value in
            let head = value.trimmingCharacters(in: .whitespaces).uppercased()
            return prefixes.contains { head.hasPrefix($0 + "|") || head.hasPrefix($0 + ":") || head.hasPrefix($0 + " |") }
        }
    }
}
