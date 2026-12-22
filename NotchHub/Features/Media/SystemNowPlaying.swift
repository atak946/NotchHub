import Foundation
import Synchronization

/// The system-wide Now Playing state (what Control Center shows), as reported by `SystemNowPlayingWatcherScript`.
struct SystemNowPlayingSnapshot: Decodable, Equatable, Sendable {
    /// Players report whole seconds at worst; a larger gap means the two readings describe different moments.
    static let refinementTolerance: TimeInterval = 1.5

    let title: String
    /// Position at `timestamp`.
    let elapsed: TimeInterval
    /// Seconds since 1970.
    let timestamp: TimeInterval
    let duration: TimeInterval
    /// 0 while paused.
    let rate: Double

    static func decode(_ line: Data) -> SystemNowPlayingSnapshot? {
        try? JSONDecoder().decode(SystemNowPlayingSnapshot.self, from: line)
    }

    func position(at date: Date) -> TimeInterval {
        let position = elapsed + (date.timeIntervalSince1970 - timestamp) * rate
        return PlaybackMath.clamp(position, duration: duration)
    }

    /// Replaces a whole-second position with the system's precise one when both describe the same playback.
    func refine(_ track: NowPlaying, at date: Date) -> NowPlaying {
        let precise = position(at: date)
        guard track.title == title,
              track.isPlaying == (rate > 0),
              abs(precise - track.position) <= Self.refinementTolerance
        else { return track }
        return track.with(position: precise)
    }
}

/// The last snapshot, readable from any thread.
final class SystemNowPlayingStore: Sendable {
    static let shared = SystemNowPlayingStore()

    private let snapshot = Mutex<SystemNowPlayingSnapshot?>(nil)

    var latest: SystemNowPlayingSnapshot? { snapshot.withLock { $0 } }

    func update(_ new: SystemNowPlayingSnapshot?) {
        snapshot.withLock { $0 = new }
    }
}

/// Splits a byte stream into newline-terminated lines.
struct LineBuffer: Sendable {
    private static let newline = UInt8(ascii: "\n")
    private var pending = Data()

    mutating func append(_ chunk: Data) -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        while let end = pending.firstIndex(of: Self.newline) {
            lines.append(Data(pending[pending.startIndex..<end]))
            pending = Data(pending[pending.index(after: end)...])
        }
        return lines
    }
}
