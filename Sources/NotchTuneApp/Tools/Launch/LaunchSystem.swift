// Keystroke and media-key posting ported from Vorssaint
// (Sources/Vorssaint/Services/RadialMenu/RadialMenuService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

/// Play, next and previous, as the keyboard's own keys send them.
enum LaunchMediaKey: String, Codable, CaseIterable, Sendable {
    case playPause, next, previous

    var title: String {
        switch self {
        case .playPause: "Play or pause"
        case .next: "Next track"
        case .previous: "Previous track"
        }
    }

    var symbol: String {
        switch self {
        case .playPause: "playpause.fill"
        case .next: "forward.fill"
        case .previous: "backward.fill"
        }
    }

    /// NX_KEYTYPE_PLAY, _FAST and _REWIND.
    var keyType: Int {
        switch self {
        case .playPause: 16
        case .next: 19
        case .previous: 20
        }
    }
}

/// Everything the launchers do to the Mac, replaceable in tests.
@MainActor
struct LaunchSystem {
    /// Opens an app, file or folder; false when it isn't there.
    var open: (String) -> Bool
    var openURL: (URL) -> Void
    var reveal: (String) -> Void
    var copy: (String) -> Void
    /// Types text where the cursor is.
    var type: (String) -> Void
    var press: (ToolShortcut) -> Void
    var mediaKey: (LaunchMediaKey) -> Void
    var raiseWindow: (Int32, String, Int) -> Void
    /// Runs a script with one argument and returns what it printed.
    var runScript: (String, String) async -> LaunchScriptResult
    var now: () -> Double = { Date().timeIntervalSince1970 }

    static let live = LaunchSystem(
        open: { path in
            guard FileManager.default.fileExists(atPath: path) else { return false }
            let url = URL(fileURLWithPath: path)
            if path.hasSuffix(".app") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
            return true
        },
        openURL: { NSWorkspace.shared.open($0) },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)]) },
        copy: { SystemActions.copy($0) },
        type: { text in afterModifiersRelease { LaunchKeys.type(text) } },
        press: { shortcut in afterModifiersRelease { LaunchKeys.press(shortcut) } },
        mediaKey: { key in afterModifiersRelease { LaunchKeys.press(key) } },
        raiseWindow: { pid, title, index in Task { await CommandBarWindows.raise(pid: pid, title: title, index: index) } },
        runScript: { await LaunchScript.run($0, argument: $1) }
    )

    /// Waits for the keys that opened the panel to come up, or what's posted
    /// merges with the ones still held. Gives up after a second and a half.
    private static func afterModifiersRelease(_ post: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            for _ in 0..<100 {
                let held = CGEventSource.flagsState(.combinedSessionState)
                    .intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl])
                if held.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(15))
            }
            // The panel has to be gone and the app behind it listening.
            try? await Task.sleep(for: .milliseconds(60))
            post()
        }
    }
}

enum LaunchKeys {
    static func press(_ shortcut: ToolShortcut) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: down)
            else { return }
            event.flags = eventFlags(shortcut)
            event.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
            event.post(tap: .cghidEventTap)
        }
    }

    /// The flags a real press carries: arrows and F keys come with Fn (and
    /// the arrows with the keypad flag), and system shortcuts look for them.
    static func eventFlags(_ shortcut: ToolShortcut) -> CGEventFlags {
        var flags: CGEventFlags = []
        if shortcut.flags.contains(.command) { flags.insert(.maskCommand) }
        if shortcut.flags.contains(.option) { flags.insert(.maskAlternate) }
        if shortcut.flags.contains(.control) { flags.insert(.maskControl) }
        if shortcut.flags.contains(.shift) { flags.insert(.maskShift) }
        switch Int(shortcut.keyCode) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            flags.formUnion([.maskSecondaryFn, .maskNumericPad])
        case kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete,
             kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
             kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20:
            flags.insert(.maskSecondaryFn)
        default: break
        }
        return flags
    }

    static func press(_ key: LaunchMediaKey) {
        for down in [true, false] {
            let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: down ? 0xA00 : 0xB00),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, subtype: 8,
                data1: (key.keyType << 16) | ((down ? 0xA : 0xB) << 8), data2: -1
            )?.cgEvent
            event?.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
            event?.post(tap: .cghidEventTap)
        }
    }

    static func type(_ text: String) {
        // Never into a password field.
        guard !IsSecureEventInputEnabled() else { return }
        var characters = Array(text.utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { return }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: &characters)
            event.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
            event.post(tap: .cghidEventTap)
        }
    }
}

struct LaunchScriptResult: Equatable, Sendable {
    var output: String
    var succeeded: Bool
    var timedOut = false
}

/// Runs one of the user's scripts, off the main thread and for a bounded time.
enum LaunchScript {
    static let maxOutput = 64 * 1024

    static func run(_ path: String, argument: String, timeout: TimeInterval = 15) async -> LaunchScriptResult {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return LaunchScriptResult(
                output: FileManager.default.fileExists(atPath: path)
                    ? "This file isn't executable. Run chmod +x on it first." : "There's no script at \(path).",
                succeeded: false
            )
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = argument.isEmpty ? [] : [argument]
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let box = ProcessBox(process)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: box.run(timeout: timeout))
                }
            }
        } onCancel: {
            box.stop()
        }
    }

    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = Data()
        var data: Data { lock.withLock { stored } }

        /// Past the cap it keeps reading and throws it away, or a chatty
        /// script would block on a full pipe.
        func append(_ chunk: Data) {
            lock.withLock { stored.append(chunk.prefix(max(0, LaunchScript.maxOutput - stored.count))) }
        }
    }

    private final class ProcessBox: @unchecked Sendable {
        private let process: Process
        private let lock = NSLock()
        private var isStopped = false

        init(_ process: Process) { self.process = process }

        func stop() {
            lock.withLock {
                isStopped = true
                if process.isRunning { process.terminate() }
            }
        }

        func run(timeout: TimeInterval) -> LaunchScriptResult {
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            let started = lock.withLock { () -> Bool in
                guard !isStopped else { return false }
                return (try? process.run()) != nil
            }
            guard started else { return LaunchScriptResult(output: "The script couldn't start.", succeeded: false) }
            // Read as it comes rather than to the end of the pipe: a program
            // the script leaves running keeps the pipe open for good.
            let output = OutputBox()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil } else { output.append(chunk) }
            }
            let limit = DispatchWorkItem { [self] in stop() }
            let kill = DispatchWorkItem { [self] in if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: limit)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout + 2, execute: kill)
            process.waitUntilExit()
            limit.cancel()
            kill.cancel()
            // What was written just before the end is still on its way.
            Thread.sleep(forTimeInterval: 0.05)
            pipe.fileHandleForReading.readabilityHandler = nil
            let data = output.data
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let timedOut = lock.withLock { isStopped }
            let succeeded = process.terminationStatus == 0 && !timedOut
            if !text.isEmpty { return LaunchScriptResult(output: text, succeeded: succeeded, timedOut: timedOut) }
            return LaunchScriptResult(
                output: succeeded ? "Done." : timedOut ? "Stopped: it took too long." : "The script failed.",
                succeeded: succeeded, timedOut: timedOut
            )
        }
    }
}
