import Foundation

/// One mirrored notification kept for the "Bildirimler" tab.
struct NotificationHistoryEntry: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    /// Banner app name, used to reopen the app.
    let app: String
    let appName: String
    let bundleID: String?
    let title: String
    /// Full text; always `nil` for apps whose content is hidden, so it never reaches the disk.
    let text: String?
    let isContentHidden: Bool
    let canOpen: Bool
    let date: Date
}
