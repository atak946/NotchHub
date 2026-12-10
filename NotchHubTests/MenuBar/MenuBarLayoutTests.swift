import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import NotchHub

struct MenuBarLayoutTests {
    private let screens = [CGRect(x: 0, y: 0, width: 2056, height: 1329), CGRect(x: -1920, y: 249, width: 1920, height: 1080)]

    private func item(_ id: String, x: CGFloat, y: CGFloat = 252, width: CGFloat = 24) -> MenuBarItem {
        MenuBarItem(
            id: id, pid: 1, bundleID: nil, name: id, value: nil, identifier: nil,
            frame: CGRect(x: x, y: y, width: width, height: 24), element: AXUIElementCreateSystemWide()
        )
    }

    @Test func hiddenItemsAreLeftOfTheDividerOnItsBar() {
        let divider = CGRect(x: -5262, y: 249, width: 5016, height: 30)
        let items = [
            item("visible", x: -238), item("second", x: -5511), item("first", x: -5589),
            item("other bar", x: -6000, y: 2), item("not placed", x: 7, y: 1328),
        ]
        #expect(MenuBarLayout.hiddenItems(in: items, divider: divider).map(\.id) == ["first", "second"])
    }

    @Test func chevronMustBeRightOfTheDivider() {
        let left = CGRect(x: 100, y: 0, width: 20, height: 30)
        let right = CGRect(x: 130, y: 0, width: 20, height: 30)
        #expect(MenuBarLayout.canHide(chevron: right, divider: left))
        #expect(!MenuBarLayout.canHide(chevron: left, divider: right))
    }

    @Test func onScreenNeedsAWholeIconOnAMenuBar() {
        #expect(MenuBarLayout.isOnScreen(CGRect(x: -573, y: 252, width: 26, height: 24), screens: screens))
        #expect(!MenuBarLayout.isOnScreen(CGRect(x: -5589, y: 252, width: 26, height: 24), screens: screens))
        #expect(!MenuBarLayout.isOnScreen(CGRect(x: 7, y: 1328, width: 24, height: 24), screens: screens))
        #expect(!MenuBarLayout.isOnScreen(.zero, screens: screens))
    }

    @Test func itemsUnderTheNotchAreDetected() {
        let notches = [CGRect(x: 840, y: 0, width: 376, height: 37)]
        #expect(MenuBarLayout.overlapsNotch(CGRect(x: 900, y: 6, width: 24, height: 24), notches: notches))
        #expect(MenuBarLayout.overlapsNotch(CGRect(x: 1200, y: 6, width: 24, height: 24), notches: notches))
        #expect(!MenuBarLayout.overlapsNotch(CGRect(x: 1300, y: 6, width: 24, height: 24), notches: notches))
        #expect(!MenuBarLayout.overlapsNotch(CGRect(x: 900, y: 6, width: 24, height: 24), notches: []))
    }

    @Test func iconsKeepTheirDistanceFromTheRightEdgeOnOtherDisplays() {
        let onExternal = CGRect(x: -817, y: 251, width: 24, height: 24)
        let onBuiltIn = MenuBarLayout.mirrored(onExternal, from: screens, onto: screens[0])
        #expect(onBuiltIn == CGRect(x: 1239, y: 2, width: 24, height: 24))
        #expect(MenuBarLayout.mirrored(onExternal, from: screens, onto: screens[1]) == onExternal)
        let offScreen = CGRect(x: -5589, y: 251, width: 24, height: 24)
        #expect(MenuBarLayout.mirrored(offScreen, from: screens, onto: screens[0]) == offScreen)
    }

    @Test func newItemsGoLeftOfTheSystemIcons() {
        let system = [CGRect(x: -126, y: 253, width: 118, height: 22), CGRect(x: -238, y: 253, width: 16, height: 22)]
        #expect(MenuBarLayout.preferredPosition(systemItems: system, screens: screens) == 238)
        #expect(MenuBarLayout.preferredPosition(systemItems: [], screens: screens) == nil)
    }

    @Test func onlyItemsWithTheirOwnIconAreListed() {
        func window(_ id: CGWindowID, x: CGFloat) -> MenuBarHostWindow {
            MenuBarHostWindow(id: id, ownerPID: 1, frame: CGRect(x: x, y: 249, width: 38, height: 30), name: nil)
        }
        let items = [item("ghost", x: -5900), item("real", x: -5855), item("twin", x: -5855), item("next", x: -5817)]
        let hosted = MenuBarLayout.hosted(items, by: [window(1, x: -5862), window(2, x: -5824)])
        #expect(hosted.map(\.id) == ["real", "next"])
    }

    @Test func withoutIconWindowsEachFrameIsListedOnce() {
        let items = [item("real", x: -5855), item("twin", x: -5855.3), item("next", x: -5817)]
        #expect(MenuBarLayout.uniqueFrames(items).map(\.id) == ["real", "next"])
    }

    @Test func appsRightOfTheDividerStayShown() {
        func app(_ bundleID: String, x: CGFloat, y: CGFloat = 252) -> MenuBarItem {
            MenuBarItem(
                id: bundleID, pid: 1, bundleID: bundleID, name: bundleID, value: nil, identifier: nil,
                frame: CGRect(x: x, y: y, width: 24, height: 24), element: AXUIElementCreateSystemWide()
            )
        }
        let divider = CGRect(x: -500, y: 249, width: 12, height: 30)
        let items = [app("left", x: -560), app("right", x: -460), app("other bar", x: -460, y: 2)]
        #expect(MenuBarLayout.shownBundleIDs(in: items, divider: divider) == ["right"])
    }

    @Test func onlyControlCentersOwnIconsCountAsSystem() {
        #expect(MenuBarItem.isSystemIdentifier("com.apple.menuextra.wifi"))
        #expect(!MenuBarItem.isSystemIdentifier(nil))
        #expect(!MenuBarItem.isSystemIdentifier(""))
        #expect(!MenuBarItem.isSystemIdentifier("com.parallels.desktop.console"))
    }

    @Test func hostWindowSharesTheIconsCenter() {
        let window = MenuBarHostWindow(id: 1, ownerPID: 1, frame: CGRect(x: -5364, y: 249, width: 64, height: 30), name: nil)
        #expect(window.hosts(CGRect(x: -5365, y: 252, width: 66, height: 24)))
        #expect(!window.hosts(CGRect(x: -5325, y: 252, width: 56, height: 24)))
        #expect(!window.hosts(CGRect(x: -5365, y: 2, width: 66, height: 24)))
    }
}

struct MenuBarStrategyStoreTests {
    @Test func keepsButtonsApartAndPersists() {
        let defaults = TestDefaults.suite(named: "MenuBarStrategy.\(UUID().uuidString)")
        var store = MenuBarStrategyStore(defaults: defaults)
        store["app", .left] = .copyMenu
        store["app", .right] = .reveal

        let reloaded = MenuBarStrategyStore(defaults: defaults)
        #expect(reloaded["app", .left] == .copyMenu)
        #expect(reloaded["app", .right] == .reveal)
        #expect(reloaded["other", .left] == nil)
    }

    @Test func ignoresUnknownAndMissingApps() {
        let defaults = TestDefaults.suite(named: "MenuBarStrategy.\(UUID().uuidString)")
        defaults.set(["app": "moveWindow"], forKey: "MenuBarContainer.strategies")
        var store = MenuBarStrategyStore(defaults: defaults)
        #expect(store["app", .left] == nil)
        store[nil, .left] = .reveal
        #expect(store[nil, .left] == nil)
    }
}

@MainActor
struct MenuBarContainerTests {
    @Test func everythingIsOffByDefault() {
        let defaults = TestDefaults.suite(named: "MenuBarContainer.\(UUID().uuidString)")
        let container = MenuBarContainer(permission: AccessibilityPermission(), defaults: defaults)
        #expect(!container.isEnabled)
        #expect(!container.showsLiveIcons)
        #expect(!container.isShowingInBar)
        #expect(container.items.isEmpty)
    }

    @Test func iconsOpenInTheMenuBarUnlessTurnedOff() {
        let defaults = TestDefaults.suite(named: "MenuBarContainer.\(UUID().uuidString)")
        let container = MenuBarContainer(permission: AccessibilityPermission(), defaults: defaults)
        #expect(container.showsIconsInBar)
        container.showsIconsInBar = false
        #expect(!MenuBarContainer(permission: AccessibilityPermission(), defaults: defaults).showsIconsInBar)
    }
}
