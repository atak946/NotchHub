import AppKit
import CoreGraphics

/// Hidden icons shown in the menu bar itself: tells when they may go again. They stay while the pointer
/// is on the bar, a button is down, or a menu or popover opened since is still open.
@MainActor
struct MenuBarRevealWatch {
    /// Time the pointer has to be away, with nothing open, before the icons are hidden again.
    static let idleTime: Duration = .seconds(2)
    static let pollInterval: Duration = .milliseconds(250)
    private static let minVisibleAlpha = 0.05
    /// Layers of the menu bar's own windows; menus and popovers sit above them.
    private static let barLayers: Set<Int> = [24, 25]
    /// Menus of any process, as macOS may draw a status item's menu for its app.
    private static let menuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))

    private let pids: Set<pid_t>
    private let before: Set<CGWindowID>

    init(pids: Set<pid_t>) {
        self.pids = pids
        before = Self.floatingWindows(of: pids)
    }

    var isBusy: Bool {
        Self.isPointerOnMenuBar || NSEvent.pressedMouseButtons != 0
            || !Self.floatingWindows(of: pids).isSubset(of: before)
    }

    private static var isPointerOnMenuBar: Bool {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.contains { screen in
            let barHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
            return NSMouseInRect(mouse, screen.frame, false) && mouse.y >= screen.frame.maxY - barHeight
        }
    }

    /// On-screen menus, popovers and panels of `pids` (windows above the ordinary layer, bar excluded),
    /// and every other process's menus but ours.
    private static func floatingWindows(of pids: Set<pid_t>) -> Set<CGWindowID> {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return Set(list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == menuLayer || (pids.contains(pid) && layer > 0 && !barLayers.contains(layer)),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > minVisibleAlpha
            else { return nil }
            return info[kCGWindowNumber as String] as? CGWindowID
        })
    }
}
