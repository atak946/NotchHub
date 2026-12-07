import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import NotchHub

/// macOS 27 tells a shown icon from a hidden one by where it is reported and what the bar draws there.
struct MenuBarShowDetectionTests {
    private func item(x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            id: "42.0", pid: 42, bundleID: "com.example.app", name: "Example", value: "3", identifier: nil,
            frame: CGRect(x: x, y: 7.5, width: 24, height: 24), element: AXUIElementCreateApplication(42)
        )
    }

    private func icon(_ pixels: [UInt8], width: Int = 2) -> MenuBarIconCapture.Icon {
        let height = pixels.count / 4 / width
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return MenuBarIconCapture.Icon(image: image, size: CGSize(width: width, height: height))
    }

    @Test func movedItemKeepsEverythingButItsFrame() {
        let original = item(x: 1378)
        let moved = original.moved(to: CGRect(x: 1676, y: 8.5, width: 24, height: 22))
        #expect(moved.id == original.id)
        #expect(moved.pid == original.pid)
        #expect(moved.bundleID == original.bundleID)
        #expect(moved.value == original.value)
        #expect(moved.frame == CGRect(x: 1676, y: 8.5, width: 24, height: 22))
    }

    @Test func samePixelsLookAlike() {
        let pixels: [UInt8] = [0, 0, 0, 255, 255, 255, 255, 255]
        #expect(icon(pixels).looksLike(icon(pixels)))
    }

    @Test func anIconSlidingByDoesNotLookAlike() {
        let first = icon([0, 0, 0, 255, 255, 255, 255, 255])
        let shifted = icon([255, 255, 255, 255, 0, 0, 0, 255])
        #expect(!first.looksLike(shifted))
    }

    @Test func differentSizesNeverLookAlike() {
        let narrow = icon([0, 0, 0, 255, 0, 0, 0, 255], width: 1)
        let wide = icon([0, 0, 0, 255, 0, 0, 0, 255], width: 2)
        #expect(!narrow.looksLike(wide))
    }
}
