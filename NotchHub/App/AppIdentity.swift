import Foundation

/// Identifiers derived from the bundle id, so forks and local builds never hardcode an owner prefix.
enum AppIdentity {
    static let fallbackBundleID = "dev.notchhub.NotchHub"
    static let bundleID = Bundle.main.bundleIdentifier ?? fallbackBundleID
    static let logSubsystem = bundleID

    /// macOS 27's menu bar ignores apps outside /Applications (~/Applications too) when hiding icons.
    static var isInApplicationsFolder: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let folders = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
        return folders.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }
}
