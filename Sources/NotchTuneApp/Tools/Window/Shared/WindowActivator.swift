// Ported from Vorssaint (Services/Switcher/WindowActivator.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

/// Brings a chosen window to the front, wherever it is.
@MainActor
final class WindowActivator {
    private let system: WindowSystem
    private var task: Task<Void, Never>?

    init(system: WindowSystem) {
        self.system = system
    }

    func activate(_ window: AppWindow) {
        task?.cancel()
        let pid = window.app.pid
        // Unhiding an app that isn't hidden would still bring all of its
        // windows forward.
        if window.isHidden { system.unhide(pid) }
        guard let handle = window.handle else {
            system.activate(pid)
            return
        }
        task = Task { [system] in
            if window.isMinimized {
                await WindowWork.inOrder { _ = system.access.setMinimized(false, handle) }
            }
            let isForward = await WindowWork.inOrder { system.bringForward(handle.id, pid) }
            guard !Task.isCancelled else { return }
            // Activating the app is also what takes the user to the Space a
            // window is parked on; the call above no longer does.
            if !isForward || window.isElsewhere { system.activate(pid) }
            await WindowWork.inOrder { _ = system.access.raise(handle) }

            // An app still busy with its own activation can put another of
            // its windows back on top, and a window on another Space can't be
            // reached until the Space is showing. Look once more.
            try? await Task.sleep(for: .milliseconds(window.isElsewhere ? 650 : 180))
            guard !Task.isCancelled, system.frontApp()?.pid == pid else { return }
            await WindowWork.inOrder {
                guard system.access.focusedWindow(of: pid)?.handle.id != handle.id,
                      let live = system.access.window(handle.id, of: pid)
                else { return }
                _ = system.access.raise(live.handle)
            }
        }
    }
}
