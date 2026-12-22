import Foundation
import OSLog
import Synchronization

/// Pushes changes of the system-wide Now Playing state, which browsers update on every play, pause, seek and track
/// change.
///
/// macOS only answers MediaRemote queries from Apple-signed processes, so a small script runs inside `osascript` and
/// prints one JSON line per change. Without it the media service still works, on its polling schedule.
@MainActor
final class SystemNowPlayingMonitor {
    /// Lets the page finish switching tracks, and merges the burst of changes a switch causes.
    static let settleDelay: Duration = .milliseconds(250)
    static let restartDelay: Duration = .seconds(30)
    static let maximumRestarts = 5
    private static let executable = URL(fileURLWithPath: "/usr/bin/osascript")

    private let store: SystemNowPlayingStore
    private let isEnabled: @Sendable () -> Bool
    private let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "Media")
    private var onChange: (@MainActor () -> Void)?
    private var process: Process?
    private var restarts = 0
    private var restartTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var defaultsToken: (any NSObjectProtocol)?

    init(store: SystemNowPlayingStore = .shared, isEnabled: @escaping @Sendable () -> Bool = { WebPlayerSettings.isEnabled() }) {
        self.store = store
        self.isEnabled = isEnabled
    }

    func start(onChange: @escaping @MainActor () -> Void) {
        guard self.onChange == nil else { return }
        self.onChange = onChange
        defaultsToken = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncWithSetting() }
        }
        syncWithSetting()
    }

    func stop() {
        onChange = nil
        if let defaultsToken {
            NotificationCenter.default.removeObserver(defaultsToken)
        }
        defaultsToken = nil
        terminate()
    }

    // MARK: Private

    /// Only browser players need the watcher, so it follows their opt-in.
    private func syncWithSetting() {
        if isEnabled() {
            if process == nil, restartTask == nil, restarts < Self.maximumRestarts { launch() }
        } else if process != nil || restartTask != nil {
            terminate()
        }
    }

    private func launch() {
        let process = Process()
        process.executableURL = Self.executable
        process.arguments = ["-l", "JavaScript", "-e", SystemNowPlayingWatcherScript.source]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let buffer = Mutex(LineBuffer())
        let store = store
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            guard let line = buffer.withLock({ $0.append(chunk) }).last else { return }
            store.update(SystemNowPlayingSnapshot.decode(line))
            Task { @MainActor in self?.scheduleChange() }
        }
        process.terminationHandler = { [weak self] ended in
            let id = ObjectIdentifier(ended)
            Task { @MainActor in self?.didTerminate(id) }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            logger.error("Now Playing watcher failed to launch: \(String(describing: error), privacy: .public)")
            restarts = Self.maximumRestarts
        }
    }

    private func terminate() {
        restartTask?.cancel()
        restartTask = nil
        settleTask?.cancel()
        settleTask = nil
        restarts = 0
        let running = process
        process = nil
        running?.terminate()
        store.update(nil)
    }

    private func didTerminate(_ id: ObjectIdentifier) {
        guard let process, ObjectIdentifier(process) == id else { return }
        self.process = nil
        store.update(nil)
        restarts += 1
        logger.error("Now Playing watcher ended (\(self.restarts, privacy: .public))")
        guard restarts < Self.maximumRestarts else { return }
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: Self.restartDelay)
            guard !Task.isCancelled, let self else { return }
            self.restartTask = nil
            self.syncWithSetting()
        }
    }

    private func scheduleChange() {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            self?.onChange?()
        }
    }
}

/// JavaScript for Automation run by `osascript`. Prints the current state, then again on every change, and exits once
/// NotchHub is gone.
enum SystemNowPlayingWatcherScript {
    static let source = """
    ObjC.import('Foundation');
    function run() {
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
      ObjC.bindFunction('MRMediaRemoteRegisterForNowPlayingNotifications', ['void', ['id']]);
      ObjC.bindFunction('getppid', ['int', []]);
      const parent = $.getppid();
      const request = $.NSClassFromString('MRNowPlayingRequest');
      const output = $.NSFileHandle.fileHandleWithStandardOutput;
      const prefix = 'kMRMediaRemoteNowPlayingInfo';
      let last = '';
      function report() {
        let line = '{}';
        try {
          const info = request.localNowPlayingItem.nowPlayingInfo;
          const get = (key) => {
            const value = info.objectForKey(prefix + key);
            return value.isNil() ? null : ObjC.unwrap(value);
          };
          const stamp = get('Timestamp');
          line = JSON.stringify({
            title: get('Title') || '', elapsed: get('ElapsedTime') || 0,
            timestamp: (stamp ? stamp.getTime() : Date.now()) / 1000,
            duration: get('Duration') || 0, rate: get('PlaybackRate') || 0
          });
        } catch (error) {}
        if (line === last) return;
        last = line;
        output.writeData($(line + '\\n').dataUsingEncoding($.NSUTF8StringEncoding));
      }
      ObjC.registerSubclass({
        name: 'NotchHubNowPlayingObserver',
        methods: { 'changed:': { types: ['void', ['id']], implementation: function () { report(); } } }
      });
      const observer = $.NotchHubNowPlayingObserver.alloc.init;
      ['InfoDidChange', 'ApplicationIsPlayingDidChange', 'ApplicationDidChange'].forEach((name) => {
        $.NSNotificationCenter.defaultCenter.addObserverSelectorNameObject(
          observer, 'changed:', 'kMRMediaRemoteNowPlaying' + name + 'Notification', $());
      });
      $.MRMediaRemoteRegisterForNowPlayingNotifications($.NSOperationQueue.mainQueue.underlyingQueue);
      report();
      while ($.getppid() === parent) {
        $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(5));
      }
    }
    """
}
