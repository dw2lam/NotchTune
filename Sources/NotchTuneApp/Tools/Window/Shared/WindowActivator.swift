// Ported from Vorssaint (Services/Switcher/WindowActivator.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

/// Brings a chosen window to the front, wherever it is.
@MainActor
final class WindowActivator {
    private let system: WindowSystem
    private var task: Task<Void, Never>?
    /// A window on another desktop stayed out of reach, because macOS's
    /// shortcuts for changing desktop are off.
    var onStranded: @MainActor () -> Void = {}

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
        task = Task {
            if window.isElsewhere { await visit(handle) } else { await bring(handle, isMinimized: window.isMinimized) }
        }
    }

    /// Opens a minimized window, or a window of an app that has none, first
    /// going to `desktop` when there is one.
    func reopen(_ window: AppWindow, on desktop: UInt64?) {
        task?.cancel()
        let pid = window.app.pid
        task = Task {
            if let desktop {
                // When it can't be reached, or is gone, it opens here.
                _ = await DesktopTrip(system: system).reach(desktop, isFollowed: false)
                guard !Task.isCancelled else { return }
            }
            if window.isHidden { system.unhide(pid) }
            if let handle = window.handle { return await bring(handle, isMinimized: window.isMinimized) }
            system.activate(pid)
            system.reopen(pid)
        }
    }

    private func bring(_ handle: WindowHandle, isMinimized: Bool) async {
        let pid = handle.pid
        if isMinimized { await WindowWork.inOrder { [system] in _ = system.access.setMinimized(false, handle) } }
        let isForward = await WindowWork.inOrder { [system] in system.bringForward(handle.id, pid) }
        guard !Task.isCancelled else { return }
        if !isForward { system.activate(pid) }
        await WindowWork.inOrder { [system] in _ = system.access.raise(handle) }

        // An app still busy with its own activation can put another of its
        // windows back on top. Look once more.
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled, system.frontApp()?.pid == pid else { return }
        await WindowWork.inOrder { [system] in
            guard system.access.focusedWindow(of: pid)?.handle.id != handle.id,
                  let live = system.access.window(handle.id, of: pid)
            else { return }
            _ = system.access.raise(live.handle)
        }
    }

    /// Goes to the desktop a window is on, then brings it forward there.
    private func visit(_ handle: WindowHandle) async {
        let pid = handle.pid
        guard let desktop = system.spaces(handle.id)?.first, system.visibleSpaces?.contains(desktop) == false else {
            return await bring(handle, isMinimized: false)
        }
        // Raised before its app comes forward, the window is the one macOS
        // follows. Raising it once more in the front app may do where macOS
        // is set not to go after apps; if not, the trip goes there itself.
        let found = await WindowWork.inOrder { [system] in
            let found = system.access.find(handle.id, of: pid)
            if let found { system.access.raise(found) }
            return found
        }
        guard !Task.isCancelled else { return }
        system.activate(pid)
        if let found {
            try? await Task.sleep(for: .milliseconds(60))
            await WindowWork.inOrder { [system] in _ = system.access.raise(found) }
        }
        let hasArrived = await DesktopTrip(system: system).reach(desktop, isFollowed: true)
        guard !Task.isCancelled else { return }
        guard hasArrived else {
            if !system.canStepDesktop() { onStranded() }
            return
        }
        // macOS brings whatever is on top of a desktop forward on the way,
        // sometimes a moment after arriving, and can say the window is in
        // front before it is.
        var waited = 0.0
        for wait in [0.05, 0.2, 0.4] {
            try? await Task.sleep(for: .seconds(wait))
            waited += wait
            // A click since then has the last word.
            guard !Task.isCancelled, system.sinceClick() > waited else { return }
            let isFront = waited > 0.1 && system.frontApp()?.pid == pid
            let isForward = await WindowWork.inOrder { [system] in
                if isFront, system.access.focusedWindow(of: pid)?.handle.id == handle.id { return true }
                let isForward = system.bringForward(handle.id, pid)
                if let live = system.access.find(handle.id, of: pid) { system.access.raise(live) }
                return isForward
            }
            guard !Task.isCancelled else { return }
            if !isForward { system.activate(pid) }
        }
    }
}
