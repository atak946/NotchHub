import AppKit

/// The two status items behind the container: the chevron the user clicks and, left of it, the divider
/// whose width pushes everything further left off screen.
@MainActor
final class MenuBarDivider {
    private static let chevronName = "NotchHubMenuBarChevron"
    private static let dividerName = "NotchHubMenuBarDivider"
    /// AppKit drops a status item's saved position when it is made invisible; this keeps a copy.
    private static let savedDividerPositionKey = "MenuBarDivider.savedPosition"
    private static let hiddenLength: CGFloat = 10_000
    private static let visibleLength: CGFloat = 12
    /// Used when the system icons' place is unknown.
    private static let fallbackPosition: CGFloat = 250

    private let defaults: UserDefaults
    /// macOS 27 only: hides icons through the menu bar agent, as a long divider no longer pushes them away.
    private let restriction: MenuBarRestriction?
    private let chevron: NSStatusItem
    private let divider: NSStatusItem

    var onClick: ((NSEvent) -> Void)?
    /// macOS 27 only: apps whose icons stay in the menu bar while hiding, as last arranged by the user.
    var allowedBundleIDs: Set<String>?
    private var temporarilyAllowed: Set<String> = []

    /// `position` is the distance from the right screen edge on first use; the user can ⌘-drag afterwards.
    init(position: CGFloat?, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restriction = MenuBarRestriction.isRequired ? MenuBarRestriction() : nil
        let base = position ?? Self.fallbackPosition
        Self.restoreSavedDividerPosition(in: defaults)
        // A divider hidden when the app quit would otherwise come back invisible, with no frame to hide by.
        defaults.removeObject(forKey: Self.visibilityKey(Self.dividerName))
        Self.setPositionIfMissing(base, for: Self.chevronName, in: defaults)
        Self.setPositionIfMissing(base + 1, for: Self.dividerName, in: defaults)
        chevron = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        chevron.autosaveName = Self.chevronName
        divider = NSStatusBar.system.statusItem(withLength: Self.visibleLength)
        divider.autosaveName = Self.dividerName
        configure()
    }

    var isHiding: Bool { restriction?.isRestricting ?? (divider.length == Self.hiddenLength) }

    /// Cocoa screen coordinates.
    var chevronFrame: CGRect? { chevron.button?.window?.frame }
    var dividerFrame: CGRect? { divider.button?.window?.frame }

    var menuBarAppearance: NSAppearance? { chevron.button?.effectiveAppearance }

    @discardableResult
    func hide() -> Bool {
        guard let chevronFrame, let dividerFrame,
              MenuBarLayout.canHide(chevron: chevronFrame, divider: dividerFrame)
        else { return false }
        guard let restriction else {
            divider.length = Self.hiddenLength
            return true
        }
        // Without a layout there is nothing known to keep, and hiding everything would hide too much.
        guard restriction.isAvailable, let allowedBundleIDs else { return true }
        temporarilyAllowed = []
        restriction.restrict(allowing: allowedBundleIDs)
        setDividerVisible(false)
        return true
    }

    func reveal() {
        if let restriction {
            temporarilyAllowed = []
            restriction.release()
            setDividerVisible(true)
        }
        divider.length = Self.visibleLength
    }

    /// The chevron points up while the hidden icons are shown in the menu bar.
    func setExpanded(_ isExpanded: Bool) {
        chevron.button?.image = NSImage(
            systemSymbolName: isExpanded ? "chevron.up" : "chevron.down",
            accessibilityDescription: String(localized: "Gizli menü çubuğu simgeleri")
        )
    }

    /// macOS 27: shows hidden apps' icons while hiding, so an icon can be clicked or come into being.
    func allow(_ bundleIDs: Set<String>) {
        guard let restriction, restriction.isRestricting, let allowedBundleIDs,
              !bundleIDs.isSubset(of: temporarilyAllowed) else { return }
        temporarilyAllowed.formUnion(bundleIDs)
        restriction.restrict(allowing: allowedBundleIDs.union(temporarilyAllowed))
    }

    /// Hides the apps `allow` showed again; others shown since stay.
    func endAllowing(_ bundleIDs: Set<String>) {
        guard let restriction, restriction.isRestricting, let allowedBundleIDs,
              !temporarilyAllowed.isDisjoint(with: bundleIDs) else { return }
        temporarilyAllowed.subtract(bundleIDs)
        restriction.restrict(allowing: allowedBundleIDs.union(temporarilyAllowed))
    }

    /// Removing a status item also forgets where the user put it, so the positions are put back.
    func remove() {
        restriction?.release()
        Self.restoreSavedDividerPosition(in: defaults)
        let saved = [Self.chevronName, Self.dividerName].map { ($0, defaults.object(forKey: Self.positionKey($0))) }
        NSStatusBar.system.removeStatusItem(divider)
        NSStatusBar.system.removeStatusItem(chevron)
        for (name, position) in saved {
            defaults.set(position, forKey: Self.positionKey(name))
        }
    }

    /// Forgets positions that ended up in the wrong order; the next instance starts from the default place.
    static func resetPositions(in defaults: UserDefaults = .standard) {
        [chevronName, dividerName].forEach { defaults.removeObject(forKey: positionKey($0)) }
        defaults.removeObject(forKey: savedDividerPositionKey)
    }

    // MARK: - Private

    private func configure() {
        chevron.button?.image = NSImage(
            systemSymbolName: "chevron.down",
            accessibilityDescription: String(localized: "Gizli menü çubuğu simgeleri")
        )
        chevron.button?.toolTip = String(localized: "Gizli menü çubuğu simgeleri")
        chevron.button?.target = self
        chevron.button?.action = #selector(didClick)
        chevron.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        divider.button?.title = "|"
        divider.button?.appearsDisabled = true
        divider.button?.setAccessibilityLabel(String(localized: "Gizli simgeler ayracı"))
    }

    /// Hiding the divider makes AppKit forget where the user put it, so it would come back elsewhere and
    /// change which icons are hidden. The position is kept aside and written back before it shows again.
    private func setDividerVisible(_ isVisible: Bool) {
        guard divider.isVisible != isVisible else { return }
        let key = Self.positionKey(Self.dividerName)
        if isVisible {
            Self.restoreSavedDividerPosition(in: defaults)
        } else if let position = defaults.object(forKey: key) {
            defaults.set(position, forKey: Self.savedDividerPositionKey)
        }
        divider.isVisible = isVisible
        if isVisible { defaults.removeObject(forKey: Self.savedDividerPositionKey) }
    }

    private static func restoreSavedDividerPosition(in defaults: UserDefaults) {
        guard let saved = defaults.object(forKey: savedDividerPositionKey) else { return }
        defaults.set(saved, forKey: positionKey(dividerName))
    }

    @objc private func didClick() {
        guard let event = NSApp.currentEvent else { return }
        onClick?(event)
    }

    private static func positionKey(_ name: String) -> String {
        "NSStatusItem Preferred Position \(name)"
    }

    private static func visibilityKey(_ name: String) -> String {
        "NSStatusItem VisibleCC \(name)"
    }

    private static func setPositionIfMissing(_ position: CGFloat, for name: String, in defaults: UserDefaults) {
        guard defaults.object(forKey: positionKey(name)) == nil else { return }
        defaults.set(position, forKey: positionKey(name))
    }
}
