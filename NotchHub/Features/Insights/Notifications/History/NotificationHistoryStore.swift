import Foundation
import Observation
import OSLog

/// Mirrored notifications of the last days, newest first, persisted across launches.
@MainActor
@Observable
final class NotificationHistoryStore {
    static let retention: TimeInterval = 7 * 24 * 60 * 60
    static let maxEntries = 500

    private enum Keys {
        static let isEnabled = "Insights.notificationHistoryEnabled"
    }

    private(set) var entries: [NotificationHistoryEntry] = []

    /// Turning history off erases what was kept.
    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.isEnabled)
            if !isEnabled { clear() }
        }
    }

    @ObservationIgnored private let storage: NotificationHistoryStorage
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "Insights")

    init(
        storage: NotificationHistoryStorage = NotificationHistoryStorage(
            directory: NotificationHistoryStorage.defaultDirectory
        ),
        defaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.storage = storage
        self.defaults = defaults
        self.now = now
        isEnabled = defaults.object(forKey: Keys.isEnabled) as? Bool ?? true
        do {
            entries = try storage.load()
        } catch {
            logger.error("Notification history could not be read; starting empty")
        }
        prune()
    }

    func record(_ entry: NotificationHistoryEntry) {
        guard isEnabled else { return }
        entries = Self.retained([entry] + entries, at: now())
        persist()
    }

    func remove(id: UUID) {
        entries = entries.filter { $0.id != id }
        persist()
    }

    func clear() {
        entries = []
        do {
            try storage.removeAll()
        } catch {
            logger.error("Notification history could not be erased")
        }
    }

    /// Drops expired entries; also runs when the tab appears, since nothing else may trigger it for days.
    func prune() {
        let kept = Self.retained(entries, at: now())
        guard kept != entries else { return }
        entries = kept
        persist()
    }

    static func retained(_ entries: [NotificationHistoryEntry], at date: Date) -> [NotificationHistoryEntry] {
        let cutoff = date.addingTimeInterval(-retention)
        return Array(entries.filter { $0.date >= cutoff }.prefix(maxEntries))
    }

    private func persist() {
        do {
            try storage.save(entries)
        } catch {
            logger.error("Notification history could not be saved")
        }
    }
}
