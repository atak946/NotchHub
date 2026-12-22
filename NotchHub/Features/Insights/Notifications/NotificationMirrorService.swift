import AppKit
import Foundation
import Observation
import OSLog

/// The last banner the mirror showed in the notch, for the Status tile.
struct MirroredNotification: Equatable, Sendable {
    let title: String
    let appName: String
    let date: Date
}

/// Mirrors macOS notification banners into the notch and (optionally) closes the native banner.
/// Reads Notification Center via Accessibility: an AXObserver gives ~0.3 s latency, polling is the safety net.
@MainActor
@Observable
final class NotificationMirrorService {
    /// Safety-net poll while no banner window exists (backs off while AX events flow, see the poll policy).
    static let idlePollInterval = NotificationMirrorPollPolicy.idleInterval
    /// Faster poll while Notification Center shows a banner window (fallback if AX events are missed).
    static let activePollInterval = NotificationMirrorPollPolicy.activeInterval
    static let untrustedRecheckInterval = NotificationMirrorPollPolicy.untrustedRecheckInterval
    static let alertDuration: Duration = .seconds(6)
    static let maxSeenIDs = 200

    private enum Keys {
        static let isEnabled = "Insights.mirrorEnabled"
        static let showsMessageText = "Insights.mirrorShowsMessageText"
        static let hidesNativeBanners = "Insights.mirrorHidesNativeBanners"
        static let scope = "Insights.mirrorScope"
        static let keywords = "Insights.mirrorKeywords"
    }

    private(set) var lastMirrored: MirroredNotification?
    private(set) var isRunning = false

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.isEnabled)
            if !isEnabled { resetBaseline() }
            if isEnabled, !oldValue { loop.kick() }
        }
    }

    var showsMessageText: Bool {
        didSet { defaults.set(showsMessageText, forKey: Keys.showsMessageText) }
    }

    var hidesNativeBanners: Bool {
        didSet { defaults.set(hidesNativeBanners, forKey: Keys.hidesNativeBanners) }
    }

    var scope: NotificationMirrorScope {
        didSet { defaults.set(scope.rawValue, forKey: Keys.scope) }
    }

    var keywords: [String] {
        didSet {
            let valid = NotificationMirrorPolicy.normalizedKeywords(keywords)
            if valid != keywords { keywords = valid }
            defaults.set(valid, forKey: Keys.keywords)
        }
    }

    /// Wired by ModuleServices to the global "alerts on and not paused" state. Unset means "cannot post",
    /// so nothing is ever dismissed without being shown in the notch.
    @ObservationIgnored var shouldPostAlert: (@MainActor () -> Bool)?

    var isAccessibilityTrusted: Bool { permission.isTrusted }

    /// Per-app "Varsayılan / İçeriği göster / İçeriği gizle" overrides of `showsMessageText`.
    let privacy: NotificationPrivacySettings
    /// Mirrored notifications kept for the "Bildirimler" tab; `nil` keeps none.
    let history: NotificationHistoryStore?

    @ObservationIgnored private let alerts: NotchAlertCenter
    @ObservationIgnored private let permission: AccessibilityPermission
    @ObservationIgnored private let reader: any NotificationBannerReading
    @ObservationIgnored private let observer: (any NotificationCenterEventObserving)?
    @ObservationIgnored private let activator: any InsightsAppActivating
    @ObservationIgnored private let ledger: NotificationMirrorLedger
    @ObservationIgnored private let clock: any InsightsClock
    @ObservationIgnored private let frontmostApp: @MainActor () -> FrontmostAppInfo
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var seen = BoundedIDSet(capacity: NotificationMirrorService.maxSeenIDs)
    @ObservationIgnored private var hasBaseline = false
    @ObservationIgnored private var hasBannerWindow = false
    @ObservationIgnored private var isPolling = false
    @ObservationIgnored private var needsRepoll = false
    @ObservationIgnored private let loop: PowerAwareLoop
    /// Consecutive polls without a banner window or a new banner; drives the idle back-off.
    @ObservationIgnored private var quietPolls = 0
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "Insights")

    init(
        alerts: NotchAlertCenter,
        permission: AccessibilityPermission,
        reader: any NotificationBannerReading = AXNotificationBannerReader(),
        observer: (any NotificationCenterEventObserving)? = nil,
        activator: any InsightsAppActivating = SystemInsightsAppActivator(),
        ledger: NotificationMirrorLedger = NotificationMirrorLedger(),
        clock: any InsightsClock = SystemInsightsClock(),
        defaults: UserDefaults = .standard,
        power: (any PowerConditionsProviding)? = nil,
        privacy: NotificationPrivacySettings? = nil,
        history: NotificationHistoryStore? = nil,
        frontmostApp: @escaping @MainActor () -> FrontmostAppInfo = NotificationMirrorService.systemFrontmostApp
    ) {
        self.history = history
        self.frontmostApp = frontmostApp
        self.privacy = privacy ?? NotificationPrivacySettings(defaults: defaults)
        self.alerts = alerts
        self.permission = permission
        self.reader = reader
        self.observer = observer
        self.activator = activator
        self.ledger = ledger
        self.clock = clock
        self.defaults = defaults
        loop = PowerAwareLoop(power: power, sleep: { try await clock.sleep(for: $0) })
        isEnabled = defaults.object(forKey: Keys.isEnabled) as? Bool ?? true
        showsMessageText = defaults.object(forKey: Keys.showsMessageText) as? Bool ?? true
        hidesNativeBanners = defaults.object(forKey: Keys.hidesNativeBanners) as? Bool ?? true
        scope = defaults.string(forKey: Keys.scope).flatMap(NotificationMirrorScope.init(rawValue:)) ?? .allApps
        keywords = NotificationMirrorPolicy.normalizedKeywords(
            defaults.stringArray(forKey: Keys.keywords) ?? NotificationMirrorPolicy.defaultKeywords
        )
    }

    // MARK: - Lifecycle

    func start() {
        guard !loop.isActive else { return }
        isRunning = true
        loop.start { [weak self] in
            guard let self else { return nil }
            await self.poll()
            return self.nextDelay()
        }
    }

    func stop() {
        loop.stop()
        observer?.detach()
        isRunning = false
        resetBaseline()
    }

    /// One read of Notification Center; repeats once if an AX event arrived meanwhile.
    func poll() async {
        guard !isPolling else {
            needsRepoll = true
            return
        }
        isPolling = true
        defer { isPolling = false }
        repeat {
            needsRepoll = false
            await pollOnce()
        } while needsRepoll
    }

    func open(app: String) {
        activator.activate(appNamed: app)
    }

    // MARK: - Keywords

    func addKeyword(_ keyword: String) {
        keywords = keywords + [keyword]
    }

    func removeKeyword(_ keyword: String) {
        keywords = keywords.filter { $0 != keyword }
    }

    // MARK: - Private

    private func pollOnce() async {
        guard isEnabled else { return }
        guard permission.refresh() else {
            observer?.detach()
            resetBaseline()
            return
        }
        observer?.attach { [weak self] in
            guard let self, self.isRunning else { return }
            self.quietPolls = 0
            if self.loop.isActive {
                self.loop.kick()
            } else {
                Task { await self.poll() }
            }
        }
        let reader = self.reader
        guard let snapshot = await Task.detached(operation: { reader.readSnapshot() }).value else {
            logger.debug("Notification Center banners unavailable")
            return
        }
        await apply(snapshot)
    }

    private func apply(_ snapshot: NotificationCenterSnapshot) async {
        hasBannerWindow = snapshot.hasBannerWindow
        let fresh = snapshot.banners.filter { seen.insert($0.id) }
        quietPolls = hasBannerWindow || !fresh.isEmpty ? 0 : quietPolls + 1
        guard hasBaseline else {
            hasBaseline = true
            return
        }
        let canPost = shouldPostAlert?() ?? false
        let frontmost = fresh.isEmpty ? FrontmostAppInfo.none : frontmostApp()
        for banner in fresh {
            let decision = NotificationMirrorPolicy.decision(
                for: banner, scope: scope, keywords: keywords, canPost: canPost, hidesNative: hidesNativeBanners,
                frontmost: frontmost
            )
            guard case .mirror(let dismissNative) = decision else { continue }
            post(banner)
            if dismissNative { await dismiss(banner) }
        }
    }

    private func post(_ banner: NotificationBanner) {
        let app = banner.app
        let bundleID = KnownApps.bundleID(forName: app)
        let content = NotificationMirrorPolicy.content(
            for: banner, keywords: keywords, showsMessageText: showsContent(app: app, bundleID: bundleID)
        )
        var openAction: (@MainActor () -> Void)?
        if NotificationMirrorPolicy.canOpen(app: app) {
            openAction = { [weak self] in self?.open(app: app) }
        }
        let now = clock.now
        if let key = content.messagingKey {
            ledger.record(appKey: key, at: now)
        }
        lastMirrored = MirroredNotification(title: content.title, appName: MessagingApp.displayName(for: app), date: now)
        let fullText = NotificationMirrorPolicy.fullText(for: banner, keywords: keywords)
        let isHidden = content.concealedSubtitle != nil
        history?.record(NotificationHistoryEntry(
            id: UUID(),
            app: app,
            appName: MessagingApp.displayName(for: app),
            bundleID: bundleID,
            // The title names the sender, which hidden content must not leave on disk either.
            title: isHidden ? MessagingApp.displayName(for: app) : content.title,
            text: isHidden ? nil : fullText,
            isContentHidden: isHidden,
            canOpen: openAction != nil,
            date: now
        ))
        alerts.post(NotchAlert(
            module: .status,
            systemImage: content.systemImage,
            title: content.title,
            subtitle: content.subtitle,
            style: .info,
            coalescingKey: content.coalescingKey,
            autoDismissAfter: Self.alertDuration,
            actionTitle: openAction == nil ? nil : String(localized: "Aç"),
            action: openAction,
            appBundleID: bundleID,
            appName: MessagingApp.displayName(for: app),
            sender: content.messagingKey == nil ? nil : content.title,
            concealedSubtitle: content.concealedSubtitle,
            fullText: fullText,
            muteBehavior: .hold
        ))
    }

    /// Records the app as recently seen and resolves its per-app override against the global toggle.
    private func showsContent(app: String, bundleID: String?) -> Bool {
        guard let identity = NotificationAppIdentity(bundleID: bundleID, name: MessagingApp.displayName(for: app)) else {
            return showsMessageText
        }
        privacy.recordSeen(identity)
        return privacy.showsContent(for: identity, globalShowsText: showsMessageText)
    }

    private func dismiss(_ banner: NotificationBanner) async {
        let reader = self.reader
        let id = banner.id
        let closed = await Task.detached(operation: { reader.dismiss(bannerID: id) }).value
        if !closed { logger.debug("Could not close a mirrored notification banner") }
    }

    private func resetBaseline() {
        seen.removeAll()
        hasBaseline = false
        hasBannerWindow = false
        quietPolls = 0
    }

    static func systemFrontmostApp() -> FrontmostAppInfo {
        let app = NSWorkspace.shared.frontmostApplication
        return FrontmostAppInfo(name: app?.localizedName, bundleID: app?.bundleIdentifier)
    }

    /// `nil` idles the loop while mirroring is off; enabling it kicks the loop again.
    private func nextDelay() -> Duration? {
        guard isEnabled else { return nil }
        return NotificationMirrorPollPolicy.delay(
            isTrusted: permission.isTrusted,
            hasBannerWindow: hasBannerWindow,
            isObserverAttached: observer?.isAttached ?? false,
            quietPolls: quietPolls
        )
    }
}
