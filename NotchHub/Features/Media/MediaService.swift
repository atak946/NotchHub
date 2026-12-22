import AppKit
import Observation
import OSLog

/// Reads the running players on push events (with a slow safety-net poll), picks the track to show
/// and forwards playback commands.
@MainActor
@Observable
final class MediaService {
    static let activePollInterval = MediaPollPolicy.playingInterval
    static let idlePollInterval = MediaPollPolicy.idleInterval
    static let defaultCommandRefreshDelay: Duration = .milliseconds(350)
    static let artworkCacheCapacity = 32
    /// Downloads per track before giving up, so one timeout does not leave the track without a cover.
    static let maximumArtworkAttempts = 3

    static var defaultProviders: [any MediaProvider] {
        [SpotifyProvider(), MusicProvider(), WebPlayerProvider(source: .youtubeMusic), WebPlayerProvider(source: .youtube)]
    }

    /// Lyrics for the shown track, loaded on demand by the lyrics view.
    @ObservationIgnored let lyrics: LyricsService

    private(set) var nowPlaying: NowPlaying?
    private(set) var artwork: NSImage?
    /// The shown track followed the previous one by itself; false after a skip or a manual pick, in any app.
    @ObservationIgnored private(set) var didAutoAdvance = false
    /// Players for which macOS denied Automation access.
    private(set) var permissionDeniedSources: Set<MediaSource> = []
    /// Web players whose browser has "Allow JavaScript from Apple Events" turned off.
    private(set) var javaScriptBlockedSources: Set<MediaSource> = []

    /// True while a track is loaded (playing or paused).
    var hasCompactContent: Bool { nowPlaying != nil }

    @ObservationIgnored private let providers: [any MediaProvider]
    @ObservationIgnored private let clock: any MediaClock
    @ObservationIgnored private let commandRefreshDelay: Duration
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "Media")
    @ObservationIgnored private var snapshotDate: Date
    @ObservationIgnored private let loop = PowerAwareLoop()
    @ObservationIgnored private let events: (any MediaPlaybackEventSource)?
    /// The running cover download, exposed for tests.
    @ObservationIgnored private(set) var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var artworkCache = BoundedCache<String, NSImage>(capacity: MediaService.artworkCacheCapacity)
    @ObservationIgnored private var currentArtworkID: String?
    @ObservationIgnored private var artworkAttempts = 0
    @ObservationIgnored private var needsArtworkRetry = false
    /// Bumped by every command so that polls started earlier cannot overwrite the optimistic state.
    @ObservationIgnored private var commandGeneration = 0
    /// The last command's task, exposed for tests.
    @ObservationIgnored private(set) var pendingCommand: Task<Void, Never>?

    init(
        providers: [any MediaProvider] = MediaService.defaultProviders,
        clock: any MediaClock = SystemMediaClock(),
        commandRefreshDelay: Duration = MediaService.defaultCommandRefreshDelay,
        events: (any MediaPlaybackEventSource)? = SystemMediaPlaybackEvents(),
        lyrics: LyricsService? = nil
    ) {
        self.providers = providers
        self.lyrics = lyrics ?? LyricsService()
        self.events = events
        self.clock = clock
        self.commandRefreshDelay = commandRefreshDelay
        snapshotDate = clock.now
    }

    // MARK: Lifecycle

    func start() {
        guard !loop.isActive else { return }
        events?.start { [weak self] in self?.loop.kick() }
        loop.start { [weak self] in
            guard let self else { return nil }
            let anyRunning = await self.refresh()
            let nowPlaying = self.nowPlaying
            return MediaPollPolicy.interval(
                anyPlayerRunning: anyRunning,
                isPlaying: nowPlaying?.isPlaying == true,
                hasPushEvents: nowPlaying?.source.hasPushEvents ?? true,
                remaining: nowPlaying.map { $0.duration - self.currentPosition }
            )
        }
    }

    func stop() {
        events?.stop()
        loop.stop()
    }

    // MARK: Position

    /// Playback position extrapolated to `date` from the last poll.
    func position(at date: Date) -> TimeInterval {
        guard let nowPlaying else { return 0 }
        return PlaybackMath.interpolatedPosition(
            base: nowPlaying.position,
            snapshotDate: snapshotDate,
            now: date,
            isPlaying: nowPlaying.isPlaying,
            duration: nowPlaying.duration
        )
    }

    var currentPosition: TimeInterval { position(at: clock.now) }

    // MARK: Commands

    func playPause() {
        guard let provider = activeProvider else { return }
        if let nowPlaying {
            applyOptimistic(nowPlaying.with(position: currentPosition, isPlaying: !nowPlaying.isPlaying))
        }
        perform("playPause") { try await provider.playPause() }
    }

    func next() {
        guard let provider = activeProvider else { return }
        nowPlaying.map { applyOptimistic($0.with(position: 0)) }
        perform("next") { try await provider.next() }
    }

    func previous() {
        guard let provider = activeProvider else { return }
        nowPlaying.map { applyOptimistic($0.with(position: 0)) }
        perform("previous") { try await provider.previous() }
    }

    func seek(to position: TimeInterval) {
        guard let nowPlaying, let provider = provider(for: nowPlaying.source) else { return }
        let target = PlaybackMath.clamp(position, duration: nowPlaying.duration)
        applyOptimistic(nowPlaying.with(position: target))
        perform("seek") { try await provider.seek(to: target) }
    }

    func setLiked(_ liked: Bool) {
        updateExtras("like") { $0.isLiked = liked } command: { try await $0.setLiked(liked) }
    }

    func setShuffling(_ shuffling: Bool) {
        updateExtras("shuffle") { $0.isShuffling = shuffling } command: { try await $0.setShuffling(shuffling) }
    }

    func setRepeatMode(_ mode: RepeatMode) {
        updateExtras("repeat") { $0.repeatMode = mode } command: { try await $0.setRepeatMode(mode) }
    }

    /// Player volume, `0...1`.
    func setVolume(_ volume: Double) {
        let clamped = min(max(volume, 0), 1)
        updateExtras("volume") { $0.volume = clamped } command: { try await $0.setVolume(clamped) }
    }

    func setPlaybackRate(_ rate: Double) {
        updateExtras("rate") { $0.playbackRate = rate } command: { try await $0.setPlaybackRate(rate) }
    }

    /// Jumps forward (positive) or back (negative) from the extrapolated position.
    func skip(by seconds: TimeInterval) {
        seek(to: currentPosition + seconds)
    }

    func togglePictureInPicture() {
        guard let provider = activeProvider else { return }
        perform("pictureInPicture") { try await provider.togglePictureInPicture() }
    }

    private func updateExtras(
        _ name: String,
        _ change: (inout PlayerExtras) -> Void,
        command: @escaping @Sendable (any MediaProvider) async throws -> Void
    ) {
        guard let nowPlaying, let provider = activeProvider else { return }
        var extras = nowPlaying.extras
        change(&extras)
        applyOptimistic(nowPlaying.with(position: currentPosition, extras: extras))
        perform(name) { try await command(provider) }
    }

    // MARK: Polling

    /// Polls every provider once. Returns whether any player is running.
    @discardableResult
    func refresh() async -> Bool {
        let generation = commandGeneration
        let results = await Self.poll(providers)
        guard generation == commandGeneration else {
            return true
        }
        updatePermissions(from: results)
        let candidates = results.compactMap { result -> NowPlaying? in
            if case .track(let track) = result { return track }
            return nil
        }
        apply(MediaSourceSelector.select(from: candidates, current: nowPlaying?.source))
        return results.contains { if case .notRunning = $0 { false } else { true } }
    }

    private nonisolated static func poll(_ providers: [any MediaProvider]) async -> [ProviderPollResult] {
        await withTaskGroup(of: (Int, ProviderPollResult).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask { (index, await pollOne(provider)) }
            }
            var results = [(Int, ProviderPollResult)]()
            for await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private nonisolated static func pollOne(_ provider: any MediaProvider) async -> ProviderPollResult {
        guard await provider.isRunning() else { return .notRunning }
        do {
            return .track(try await provider.fetchNowPlaying())
        } catch {
            return .failed(provider.source, error as? ScriptError)
        }
    }

    private func updatePermissions(from results: [ProviderPollResult]) {
        var denied = permissionDeniedSources
        var blocked = javaScriptBlockedSources
        for (provider, result) in zip(providers, results) {
            switch result {
            case .failed(let source, .javaScriptDisabled?):
                if !blocked.contains(source) {
                    logger.error("JavaScript from Apple Events is off for \(source.displayName, privacy: .public)")
                }
                blocked.insert(source)
            case .failed(let source, let error):
                if error == .notPermitted {
                    if !denied.contains(source) {
                        logger.error("Automation access denied for \(source.displayName, privacy: .public)")
                    }
                    denied.insert(source)
                } else {
                    logger.error("Polling \(source.displayName, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                }
            case .track:
                denied.remove(provider.source)
                blocked.remove(provider.source)
            case .notRunning:
                blocked.remove(provider.source)
            }
        }
        if denied != permissionDeniedSources {
            permissionDeniedSources = denied
        }
        if blocked != javaScriptBlockedSources {
            javaScriptBlockedSources = blocked
        }
    }

    // MARK: State

    private var activeProvider: (any MediaProvider)? {
        nowPlaying.flatMap { provider(for: $0.source) }
    }

    private func provider(for source: MediaSource) -> (any MediaProvider)? {
        providers.first { $0.source == source }
    }

    private func apply(_ track: NowPlaying?) {
        if track?.trackID != nowPlaying?.trackID {
            didAutoAdvance = isAutoAdvance(to: track)
        }
        snapshotDate = clock.now
        if track != nowPlaying {
            nowPlaying = track
        }
        updateArtwork(for: track)
    }

    /// A skip command rewinds the shown track first, so it never looks like a natural end.
    private func isAutoAdvance(to track: NowPlaying?) -> Bool {
        guard let track, let previous = nowPlaying, previous.source == track.source else { return false }
        return PlaybackMath.isNaturalEnd(position: currentPosition, duration: previous.duration)
    }

    private func applyOptimistic(_ track: NowPlaying) {
        commandGeneration += 1
        apply(track)
    }

    private func perform(_ name: String, _ command: @escaping @Sendable () async throws -> Void) {
        let delay = commandRefreshDelay
        pendingCommand = Task { [weak self] in
            do {
                try await command()
            } catch {
                self?.logger.error("Media command \(name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            await self?.refresh()
        }
    }

    // MARK: Artwork

    private func updateArtwork(for track: NowPlaying?) {
        guard let track, let artworkID = track.artworkID else {
            cancelArtwork()
            return
        }
        if artworkID != currentArtworkID {
            artworkAttempts = 0
        } else if !needsArtworkRetry {
            return
        }
        needsArtworkRetry = false
        artworkAttempts += 1
        currentArtworkID = artworkID
        artworkTask?.cancel()

        if let cached = artworkCache.value(for: artworkID) {
            artwork = cached
            return
        }
        guard let provider = provider(for: track.source) else { return }
        artworkTask = Task { [weak self] in
            let result = await Self.loadImage(provider: provider, track: track)
            guard !Task.isCancelled else { return }
            self?.finishArtwork(result, for: artworkID)
        }
    }

    private nonisolated static func loadImage(provider: any MediaProvider, track: NowPlaying) async -> Result<Data?, any Error> {
        do {
            return .success(try await provider.fetchArtwork(for: track))
        } catch {
            Logger(subsystem: AppIdentity.logSubsystem, category: "Media")
                .error("Artwork fetch failed: \(String(describing: error), privacy: .public)")
            return .failure(error)
        }
    }

    private func finishArtwork(_ result: Result<Data?, any Error>, for artworkID: String) {
        guard artworkID == currentArtworkID else { return }
        if case .failure = result {
            needsArtworkRetry = artworkAttempts < Self.maximumArtworkAttempts
        }
        guard let data = try? result.get(), let image = NSImage(data: data) else {
            logger.debug("No artwork for current track")
            artwork = nil
            return
        }
        artworkCache.insert(image, for: artworkID)
        artwork = image
    }

    private func cancelArtwork() {
        artworkTask?.cancel()
        artworkTask = nil
        currentArtworkID = nil
        needsArtworkRetry = false
        if artwork != nil {
            artwork = nil
        }
    }
}
