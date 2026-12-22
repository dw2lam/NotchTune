import AppKit
import Carbon.HIToolbox
import Foundation
@testable import NotchTuneApp

/// Everything the Shelf features touch, replaced: a pasteboard of its own,
/// keys that are only written down, a temporary folder.
@MainActor
final class ShelfRig {
    final class Keys: @unchecked Sendable {
        enum Key: Equatable {
            case press(Int, UInt64)
            case type(String)
        }

        private let lock = NSLock()
        private var stored: [Key] = []
        /// Runs as each key arrives, on whatever thread pressed it.
        private var reaction: (@Sendable (Key) -> Void)?

        var all: [Key] { lock.withLock { stored } }
        func react(_ reaction: @escaping @Sendable (Key) -> Void) { lock.withLock { self.reaction = reaction } }
        func add(_ key: Key) {
            let reaction = lock.withLock {
                stored.append(key)
                return self.reaction
            }
            reaction?(key)
        }
        func clear() { lock.withLock { stored = [] } }
    }

    final class Tap: ShelfTap {
        let handler: ToolEventTap.Handler
        let events: [CGEventType]
        var isRunning = false
        var hears = true
        var isWorking: Bool { isRunning && hears }
        let isAllowed: () -> Bool
        init(events: [CGEventType], isAllowed: @escaping () -> Bool, handler: @escaping ToolEventTap.Handler) {
            self.events = events
            self.isAllowed = isAllowed
            self.handler = handler
        }
        func start() -> Bool {
            isRunning = isAllowed()
            return isRunning
        }
        func stop() { isRunning = false }
    }

    final class Allowance: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = true
        var value: Bool {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// An app that isn't there, to be in front.
    final class App: NSRunningApplication, @unchecked Sendable {
        private let id: pid_t
        init(_ id: pid_t) {
            self.id = id
            super.init()
        }
        override var processIdentifier: pid_t { id }
        override var bundleIdentifier: String? { "com.example.app\(id)" }
    }

    /// The app in front, and whether a password field has the keyboard.
    var front: App?
    let isSecure = Allowance()
    /// Runs once, while a paste waits for the shortcut's keys to be let go.
    var whileWaiting: (() -> Void)?

    nonisolated(unsafe) let pasteboard: NSPasteboard
    let board: ShelfPasteboard
    let keys = Keys()
    let defaults: UserDefaults
    let context: ToolContext
    let services: ShelfServices
    let folder: URL
    let shortcuts: ToolShortcutCenter
    private(set) var taps: [Tap] = []
    /// Whether macOS allows listening to keys and pressing them.
    var isAllowed: Bool {
        get { allowance.value }
        set { allowance.value = newValue }
    }
    private let allowance: Allowance
    private let suite: String

    init() {
        suite = "notchtune.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: scratchSuite(suite))!
        nonisolated(unsafe) let pasteboard = NSPasteboard(name: .init("notchtune.tests.\(UUID().uuidString)"))
        self.pasteboard = pasteboard
        board = ShelfPasteboard { pasteboard }
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("notchtune-shelf-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var number = 0
        shortcuts = ToolShortcutCenter(registrar: .init(
            register: { _, _ in
                number += 1
                return EventHotKeyRef(bitPattern: number)
            },
            unregister: { _ in }
        ))
        let allowance = Allowance()
        self.allowance = allowance
        context = ToolContext(
            store: ToolFeatureStore(defaults: defaults),
            permissions: PermissionCenter(probe: PermissionProbe(status: { _ in allowance.value ? .allowed : .denied }, notifications: { .allowed }))
        )
        let keys = keys
        isSecure.value = false
        let isSecure = isSecure
        nonisolated(unsafe) weak var rig: ShelfRig?
        let keyboard = ShelfKeyboard(
            canReach: { _ in true },
            hasModifiersDown: {
                MainActor.assumeIsolated {
                    let run = rig?.whileWaiting
                    rig?.whileWaiting = nil
                    run?()
                }
                return false
            },
            press: { keys.add(.press(Int($0), $1.rawValue)) }, type: { keys.add(.type($0)) },
            isSecureInput: { isSecure.value }
        )
        var makeTap: ShelfKeyTap.Factory = { _, _ in fatalError() }
        makeTap = { events, handler in
            let tap = Tap(events: events, isAllowed: { rig?.isAllowed ?? false }, handler: handler)
            rig?.taps.append(tap)
            return tap
        }
        services = ShelfServices(
            permissions: context.permissions, board: board, keyboard: keyboard, shortcuts: shortcuts, makeTap: { makeTap($0, $1) },
            storage: folder.appendingPathComponent("Store", isDirectory: true), frontmost: { rig?.front }
        )
        rig = self
    }

    func close() {
        defaults.removePersistentDomain(forName: scratchSuite(suite))
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }

    func copy(_ text: String, marks: [String] = []) {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        for mark in marks { item.setString("", forType: .init(mark)) }
        pasteboard.writeObjects([item])
    }

    @discardableResult
    func file(_ name: String, _ text: String = "text") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Polls for something that happens on its own time. The limit is only
    /// reached by a failure, so it allows for a very busy Mac.
    func wait(_ seconds: Double = 30, until isDone: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if isDone() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return isDone()
    }
}

func withShelfRig(_ body: @MainActor (ShelfRig) async throws -> Void) async rethrows {
    let rig = await ShelfRig()
    do {
        try await body(rig)
        await rig.close()
    } catch {
        await rig.close()
        throw error
    }
}

/// A flat picture, as PNG.
func testPNG(width: Int = 4, height: Int = 3, red: CGFloat = 0.2) -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(srgbRed: red, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ClipboardReader.encodePNG(context.makeImage()!)!
}

func keyEvent(_ keyCode: Int, _ text: String = "", _ flags: CGEventFlags = []) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)!
    event.flags = flags
    let units = Array(text.utf16)
    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    return event
}
