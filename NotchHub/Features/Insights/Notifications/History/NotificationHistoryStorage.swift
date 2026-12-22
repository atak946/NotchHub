import Foundation

/// `history.json` under Application Support/<bundle id>/NotificationHistory, readable by the owner only.
struct NotificationHistoryStorage: Sendable {
    static let fileName = "history.json"
    private static let ownerOnlyDirectory = 0o700
    private static let ownerOnlyFile = 0o600

    let directory: URL

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appending(path: AppIdentity.bundleID, directoryHint: .isDirectory)
            .appending(path: "NotificationHistory", directoryHint: .isDirectory)
    }

    private var fileURL: URL {
        directory.appending(path: Self.fileName, directoryHint: .notDirectory)
    }

    /// Empty when there is no file yet; throws when it exists but cannot be decoded.
    func load() throws -> [NotificationHistoryEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return [] }
        return try JSONDecoder().decode([NotificationHistoryEntry].self, from: Data(contentsOf: fileURL))
    }

    func save(_ entries: [NotificationHistoryEntry]) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: Self.ownerOnlyDirectory]
        )
        try JSONEncoder().encode(entries).write(to: fileURL, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: Self.ownerOnlyFile], ofItemAtPath: fileURL.path(percentEncoded: false)
        )
    }

    /// Removes the whole folder.
    func removeAll() throws {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}
