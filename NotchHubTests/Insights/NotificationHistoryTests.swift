import Foundation
import Testing
@testable import NotchHub

@MainActor
struct NotificationHistoryTests {
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let defaults = makeInsightsTestDefaults()
    private let date = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private var storage: NotificationHistoryStorage { NotificationHistoryStorage(directory: directory) }

    private func makeStore(at now: Date? = nil) -> NotificationHistoryStore {
        let current = now ?? date
        return NotificationHistoryStore(storage: storage, defaults: defaults, now: { current })
    }

    private func entry(age: TimeInterval = 0, text: String? = "Merhaba") -> NotificationHistoryEntry {
        NotificationHistoryEntry(
            id: UUID(), app: "WhatsApp", appName: "WhatsApp", bundleID: nil, title: "Ahmet",
            text: text, isContentHidden: text == nil, canOpen: true, date: date.addingTimeInterval(-age)
        )
    }

    @Test func survivesRelaunchNewestFirst() {
        let store = makeStore()
        let old = entry(age: 60), new = entry()
        store.record(old)
        store.record(new)
        #expect(makeStore().entries == [new, old])
    }

    @Test func fileIsOwnerOnly() throws {
        makeStore().record(entry())
        let path = directory.appending(path: NotificationHistoryStorage.fileName).path(percentEncoded: false)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    @Test func expiredEntriesAreDropped() {
        let store = makeStore()
        store.record(entry())
        let later = makeStore(at: date.addingTimeInterval(NotificationHistoryStore.retention + 1))
        #expect(later.entries.isEmpty)
    }

    @Test func keepsAtMostTheCap() {
        let entries = (0...NotificationHistoryStore.maxEntries).map { entry(age: TimeInterval($0)) }
        let kept = NotificationHistoryStore.retained(entries, at: date)
        #expect(kept.count == NotificationHistoryStore.maxEntries)
        #expect(kept.first == entries.first)
    }

    @Test func turningOffErasesAndStopsRecording() {
        let store = makeStore()
        store.record(entry())
        store.isEnabled = false
        store.record(entry())
        #expect(store.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test func corruptFileStartsEmpty() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("nope".utf8).write(to: directory.appending(path: NotificationHistoryStorage.fileName))
        #expect(makeStore().entries.isEmpty)
    }

    @Test func removeDeletesOneEntry() {
        let store = makeStore()
        let first = entry(), second = entry()
        store.record(first)
        store.record(second)
        store.remove(id: second.id)
        #expect(store.entries == [first])
    }

    // MARK: - Mirror

    private func mirror(_ store: NotificationHistoryStore, alerts: NotchAlertCenter) -> (NotificationMirrorService, InsightsFakeBannerReader) {
        let reader = InsightsFakeBannerReader()
        let service = NotificationMirrorService(
            alerts: alerts, permission: AccessibilityPermission(checker: InsightsFakeTrust(trusted: true)),
            reader: reader, observer: InsightsFakeBannerObserver(), activator: InsightsFakeActivator(),
            clock: InsightsTestClock(date), defaults: defaults, history: store
        )
        service.shouldPostAlert = { true }
        return (service, reader)
    }

    private let longText = "Satır bir\n" + String(repeating: "uzun metin ", count: 20)

    private var banner: NotificationBanner {
        NotificationBanner(
            id: "1", app: "WhatsApp", title: "Ahmet",
            subtitle: nil, body: NotificationBannerParser.clean(longText),
            fullBody: NotificationBannerParser.cleanKeepingLines(longText)
        )
    }

    @Test func mirroredBannerIsRecordedInFull() async throws {
        let store = makeStore()
        let alerts = NotchAlertCenter(sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        let (service, reader) = mirror(store, alerts: alerts)
        await service.poll()
        reader.show([banner])
        await service.poll()
        let recorded = try #require(store.entries.first)
        #expect(recorded.text == banner.fullBody)
        #expect(recorded.text?.contains("\n") == true)
        #expect(!recorded.isContentHidden)
        #expect(alerts.current?.expandableText == banner.fullBody)
    }

    @Test func hiddenContentNeverReachesHistory() async throws {
        let store = makeStore()
        let alerts = NotchAlertCenter(sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        let (service, reader) = mirror(store, alerts: alerts)
        service.showsMessageText = false
        await service.poll()
        reader.show([banner])
        await service.poll()
        let recorded = try #require(store.entries.first)
        #expect(recorded.text == nil)
        #expect(recorded.isContentHidden)
        #expect(recorded.title == recorded.appName)
        #expect(alerts.current?.expandableText == nil)
        let bytes = try Data(contentsOf: directory.appending(path: NotificationHistoryStorage.fileName))
        #expect(String(decoding: bytes, as: UTF8.self).contains("uzun") == false)
        #expect(String(decoding: bytes, as: UTF8.self).contains("Ahmet") == false)
    }

    // MARK: - Tamamını oku

    @Test func expandingStopsTheCountdownAndHoldsUpdates() {
        let alerts = NotchAlertCenter(sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        alerts.post(NotchAlert(module: .status, systemImage: "bell", title: "A", subtitle: "kısa…", coalescingKey: "k", fullText: "kısa metnin tamamı"))
        alerts.expandCurrent()
        #expect(alerts.isExpanded)
        #expect(alerts.countdown == nil)
        let id = alerts.current?.id
        alerts.post(NotchAlert(module: .status, systemImage: "bell", title: "B", coalescingKey: "k"))
        #expect(alerts.current?.id == id)
        #expect(alerts.queue.count == 1)
        alerts.dismiss()
        #expect(!alerts.isExpanded)
        #expect(alerts.current?.title == "B")
    }

    @Test func hoverLimitDoesNotCloseExpandedText() async {
        let alerts = NotchAlertCenter(sleep: { duration in
            if duration < AlertTiming.maxHoverHold { try await Task.sleep(for: .seconds(3600)) }
        })
        alerts.post(NotchAlert(module: .status, systemImage: "bell", title: "A", subtitle: "kısa…", fullText: "kısa metnin tamamı"))
        alerts.isHovered = true
        alerts.expandCurrent()
        for _ in 0..<20 { await Task.yield() }
        #expect(alerts.isExpanded)
    }

    @Test func shortAlertsCannotExpand() {
        let alerts = NotchAlertCenter(sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        alerts.post(NotchAlert(module: .status, systemImage: "bell", title: "A", subtitle: "aynı", fullText: "aynı"))
        alerts.expandCurrent()
        #expect(!alerts.isExpanded)
    }

    @Test func cleanKeepingLinesCollapsesBlankRunsAndCaps() {
        #expect(NotificationBannerParser.cleanKeepingLines(" a  b\n\n\n c \n") == "a b\n\nc")
        #expect(NotificationBannerParser.cleanKeepingLines(" \n ") == nil)
        let long = String(repeating: "x", count: NotificationBannerParser.maxFullTextLength + 5)
        #expect(NotificationBannerParser.cleanKeepingLines(long)?.count == NotificationBannerParser.maxFullTextLength)
    }
}
