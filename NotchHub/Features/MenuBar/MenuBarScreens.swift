import AppKit

/// Screen geometry for the menu bar code, in the top-left based space Accessibility and the window
/// server use.
@MainActor
enum MenuBarScreens {
    private static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    static func topLeftBased(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func frames() -> [CGRect] {
        NSScreen.screens.map { topLeftBased($0.frame) }
    }

    /// The camera housing of each notched screen, top-left based, as tall as the menu bar.
    static func notchFrames() -> [CGRect] {
        NSScreen.screens.compactMap { screen in
            // Only the widths are used: they do not depend on which space the areas are given in.
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
            let width = screen.frame.width - left.width - right.width
            guard width > 0 else { return nil }
            let height = max(left.height, right.height)
            let notch = CGRect(x: screen.frame.minX + left.width, y: screen.frame.maxY - height, width: width, height: height)
            return topLeftBased(notch)
        }
    }
}
