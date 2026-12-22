import AppKit

/// Which players are running, answered from a stored value. The closed notch
/// asks several times per draw, and going through the whole list of running
/// apps takes about half a millisecond each time.
///
/// Every start and quit macOS reports drops the value, and the next question
/// reads the list again. So it's as fresh as the list, and nothing is read
/// while nobody asks. It isn't observable: reading it while drawing is safe.
final class MusicRunningPlayers: @unchecked Sendable {
    static let shared = MusicRunningPlayers(source: .workspace)

    /// Where the list comes from; tests swap in their own.
    struct Source {
        var bundleIDs: () -> [String]
        /// Calls back after every change, for as long as the result is kept.
        var watch: (@escaping @Sendable () -> Void) -> Any
    }

    private let source: Source
    private let lock = NSLock()
    private var running: Set<MusicPlayerKind>?
    /// Counts changes, so a list read just before one isn't kept after it.
    private var changes = 0
    private var watcher: Any?

    init(source: Source) {
        self.source = source
        watcher = source.watch { [weak self] in self?.listChanged() }
    }

    func contains(_ player: MusicPlayerKind) -> Bool {
        let (known, changesBefore) = lock.withLock { (running, changes) }
        if let known { return known.contains(player) }

        // Read without the lock: macOS may report a change from in here.
        let bundleIDs = Set(source.bundleIDs())
        let found = Set(MusicPlayerKind.allCases.filter { bundleIDs.contains($0.bundleID) })
        lock.withLock {
            if changes == changesBefore { running = found }
        }
        return found.contains(player)
    }

    private func listChanged() {
        lock.withLock {
            running = nil
            changes += 1
        }
    }
}

extension MusicRunningPlayers.Source {
    /// The list itself is watched, which misses nothing. The notifications
    /// come on top because they arrive once an app has finished launching or
    /// quitting, should the list have changed before the app was filled in.
    static var workspace: Self {
        Self(
            bundleIDs: {
                NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier)
            },
            watch: { changed in
                let center = NSWorkspace.shared.notificationCenter
                let names = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification]
                let tokens = names.map { name in
                    center.addObserver(forName: name, object: nil, queue: nil) { _ in changed() }
                }
                let list = NSWorkspace.shared.observe(\.runningApplications) { _, _ in changed() }
                return (list, tokens)
            }
        )
    }
}
