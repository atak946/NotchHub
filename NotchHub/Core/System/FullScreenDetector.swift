import AppKit
import Observation

/// Detects displays showing a native full-screen Space or a borderless window of the frontmost app.
@MainActor
@Observable
final class FullScreenDetector {
    private static let settleDelay: Duration = .milliseconds(450)

    private(set) var fullScreenDisplayIDs: Set<CGDirectDisplayID> = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didActivateApplicationNotification,
        ]
        for name in names {
            observers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        })
        refresh()
    }

    /// Space transitions animate, so check now and again once windows have settled.
    private func scheduleRefresh() {
        refresh()
        Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            self?.refresh()
        }
    }

    private func refresh() {
        let detected = Self.detect()
        if detected != fullScreenDisplayIDs {
            fullScreenDisplayIDs = detected
        }
    }

    private static func detect() -> Set<CGDirectDisplayID> {
        detectCoveringWindows().union(detectFullScreenSpaces())
    }

    /// Native full screen stays below the notch, so its window never covers the display; the Space type does tell.
    private static func detectFullScreenSpaces() -> Set<CGDirectDisplayID> {
        guard let spaces = ManagedSpaces.copyDisplaySpaces() else { return [] }
        let identifiers = FullScreenSpaceMatcher.fullScreenDisplayIdentifiers(in: spaces)
        guard !identifiers.isEmpty else { return [] }
        let matches = NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            guard let displayID = screen.displayID else { return nil }
            let identifier = ManagedSpaces.identifier(for: displayID)
            return FullScreenSpaceMatcher.matches(displayIdentifier: identifier, in: identifiers) ? displayID : nil
        }
        return Set(matches)
    }

    /// Borderless "full screen" (games, some players) covers the whole display from a regular Space.
    private static func detectCoveringWindows() -> Set<CGDirectDisplayID> {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let windows = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]]
        else { return [] }

        let windowBounds = windows.compactMap { window -> CGRect? in
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary)
        }

        let displayIDs = NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            guard let displayID = screen.displayID else { return nil }
            let displayBounds = CGDisplayBounds(displayID)
            let isCovered = windowBounds.contains { FullScreenMatcher.covers($0, display: displayBounds) }
            return isCovered ? displayID : nil
        }
        return Set(displayIDs)
    }
}

enum FullScreenMatcher {
    static let tolerance: CGFloat = 1

    /// Both rects use global Core Graphics coordinates (origin top-left of the primary display).
    static func covers(_ window: CGRect, display: CGRect) -> Bool {
        abs(window.minX - display.minX) <= tolerance
            && abs(window.minY - display.minY) <= tolerance
            && abs(window.width - display.width) <= tolerance
            && abs(window.height - display.height) <= tolerance
    }
}

/// Reads `CGSCopyManagedDisplaySpaces` output; pure so it can be tested without a window server.
enum FullScreenSpaceMatcher {
    /// `CGSSpaceType` of a native full-screen Space.
    static let fullScreenSpaceType = 4
    /// Reported instead of a UUID while "Displays have separate Spaces" is off: one Space spans every display.
    static let sharedSpacesIdentifier = "Main"

    static func fullScreenDisplayIdentifiers(in displaySpaces: [[String: Any]]) -> Set<String> {
        Set(displaySpaces.compactMap { display in
            guard let identifier = display["Display Identifier"] as? String,
                  let currentSpace = display["Current Space"] as? [String: Any],
                  (currentSpace["type"] as? Int) == fullScreenSpaceType
            else { return nil }
            return identifier
        })
    }

    static func matches(displayIdentifier: String?, in identifiers: Set<String>) -> Bool {
        if identifiers.contains(sharedSpacesIdentifier) { return true }
        guard let displayIdentifier else { return false }
        return identifiers.contains { $0.caseInsensitiveCompare(displayIdentifier) == .orderedSame }
    }
}

/// Private SkyLight lookup, resolved at runtime so a future macOS only loses this signal instead of crashing.
private enum ManagedSpaces {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let functions: (connection: MainConnection, copy: CopyDisplaySpaces)? = {
        let path = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
        guard let handle = dlopen(path, RTLD_LAZY),
              let connection = dlsym(handle, "CGSMainConnectionID"),
              let copy = dlsym(handle, "CGSCopyManagedDisplaySpaces")
        else { return nil }
        return (
            unsafeBitCast(connection, to: MainConnection.self),
            unsafeBitCast(copy, to: CopyDisplaySpaces.self)
        )
    }()

    static func copyDisplaySpaces() -> [[String: Any]]? {
        guard let functions else { return nil }
        return functions.copy(functions.connection())?.takeRetainedValue() as? [[String: Any]]
    }

    static func identifier(for displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}
