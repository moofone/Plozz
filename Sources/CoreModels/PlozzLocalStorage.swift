import Foundation

/// Where Plozz keeps data that should outlive a launch on this device.
///
/// Application Support where it can be created. tvOS restricts persistent local storage and refuses to create it, so there
/// the base is Caches: the system may purge it, and every store kept here rebuilds from its sources when it does. Without the
/// fallback a store's writes fail silently and its work (downloads, measurements, matches) is redone on every launch.
public enum PlozzLocalStorage {
    public static func baseDirectory(fileManager: FileManager = .default) -> URL {
        for domain in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory] {
            if let url = try? fileManager.url(for: domain, in: .userDomainMask, appropriateFor: nil, create: true) {
                return url
            }
        }
        return fileManager.temporaryDirectory
    }
}
