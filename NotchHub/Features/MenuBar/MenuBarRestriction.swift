import Foundation
import OSLog

/// The two selectors used on `MBAssessmentModeAssertion`; checked before any message is sent.
@objc private protocol AssessmentModeAssertion {
    @objc(activateWithConfiguration:completionHandler:)
    func activate(with configuration: AnyObject, completionHandler: @escaping (NSError?) -> Void)
    func invalidate()
}

/// macOS 27 draws the menu bar in `MenuBarAgent`, which ignores a long status item, so icons cannot be
/// pushed off screen any more. Instead the agent is told which apps may show icons: everything else is
/// hidden. Uses the private MenuBarClientCore framework, looked up at run time; when it is missing or
/// changed, `isAvailable` is false and nothing is hidden.
@MainActor
final class MenuBarRestriction {
    private static let frameworkPath = "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore"
    private static let configurationInit = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    /// Hosts of the system icons (clock, Control Center, Wi-Fi…), which always stay.
    nonisolated static let systemHostBundleIDs: Set<String> = [
        MenuBarItemScanner.controlCenterBundleID, "com.apple.MenuBarAgent", "com.apple.systemuiserver",
    ]
    /// Every system item identifier the agent knows of: none of Apple's own icons are hidden.
    private static let allSystemItems = (0..<256).map { NSNumber(value: $0) } as NSArray

    /// True from macOS 27 on, where icons are hidden through the agent instead of the divider's length.
    nonisolated static let isRequired = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
    )

    private let classes: (assertion: NSObject.Type, configuration: NSObject.Type)?
    private var active: AssessmentModeAssertion?
    private var pending: AssessmentModeAssertion?
    private let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "MenuBar")

    /// The agent ignores apps outside /Applications (~/Applications too), so hiding would take the chevron away too.
    private static var isInApplications: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let folders = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
        return folders.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    init() {
        guard Self.isInApplications else {
            logger.error("Menu bar icons are only hidden when NotchHub runs from the Applications folder")
            classes = nil
            return
        }
        // An unchecked message send would crash instead of degrading.
        guard dlopen(Self.frameworkPath, RTLD_NOW) != nil,
              let assertion = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
              let configuration = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type,
              assertion.instancesRespond(to: #selector(AssessmentModeAssertion.activate(with:completionHandler:))),
              assertion.instancesRespond(to: #selector(AssessmentModeAssertion.invalidate)),
              configuration.instancesRespond(to: Self.configurationInit)
        else {
            logger.error("MenuBarClientCore is missing or changed; menu bar icons cannot be hidden")
            classes = nil
            return
        }
        classes = (assertion, configuration)
    }

    var isAvailable: Bool { classes != nil }
    /// Requested or in force.
    var isRestricting: Bool { active != nil || pending != nil }

    /// Shows only the icons of `allowed` apps and of the system. The previous restriction stays until the
    /// new one is in place, so nothing flashes, and stays as well when the new one is refused.
    func restrict(allowing allowed: Set<String>) {
        pending?.invalidate()
        pending = nil
        guard let classes, let configuration = Self.configuration(classes.configuration, allowing: allowed) else { return }
        let assertion = unsafeBitCast(classes.assertion.init(), to: AssessmentModeAssertion.self)
        pending = assertion
        assertion.activate(with: configuration) { [weak self] error in
            let failure = error.map { "\($0.domain) \($0.code)" }
            Task { @MainActor in
                guard let self, self.pending === assertion else { return }
                self.pending = nil
                if let failure {
                    assertion.invalidate()
                    self.logger.error("MenuBarAgent refused to hide icons: \(failure, privacy: .public)")
                } else {
                    self.active?.invalidate()
                    self.active = assertion
                }
            }
        }
    }

    func release() {
        pending?.invalidate()
        pending = nil
        active?.invalidate()
        active = nil
    }

    /// `[[MBAssessmentModeConfiguration alloc] initWithAllowedSystemItems:allowedBundleIdentifiers:]`
    private static func configuration(_ type: NSObject.Type, allowing allowed: Set<String>) -> AnyObject? {
        let bundleIDs = allowed.union(systemHostBundleIDs).sorted() as NSArray
        // alloc returns +1, which init consumes; init returns +1 that is ours.
        let allocated = (type as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
        return allocated?.perform(configurationInit, with: allSystemItems, with: bundleIDs)?.takeRetainedValue()
    }
}
