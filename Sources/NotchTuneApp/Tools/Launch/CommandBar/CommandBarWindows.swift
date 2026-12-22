import AppKit
import ApplicationServices

struct OpenWindow: Equatable, Sendable {
    let pid: Int32
    let app: String
    let appPath: String
    let title: String
    /// Its place among the app's windows, for two with the same title.
    let index: Int
}

/// Reads and raises other apps' windows through Accessibility. Read once as
/// the bar opens, off the main thread; an app that's busy, or that the user
/// didn't allow, is skipped.
enum CommandBarWindows {
    struct App: Sendable {
        let pid: Int32
        let name: String
        let path: String
    }

    @MainActor
    static var runningApps: [App] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
            return App(pid: app.processIdentifier, name: app.localizedName ?? "", path: app.bundleURL?.path ?? "")
        }
    }

    @concurrent
    static func list(_ apps: [App]) async -> [OpenWindow] {
        var result: [OpenWindow] = []
        for app in apps {
            if Task.isCancelled { return [] }
            for (index, window) in windows(of: app.pid).enumerated() {
                guard let title = attribute(window, kAXTitleAttribute) as? String,
                      !title.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                result.append(OpenWindow(pid: app.pid, app: app.name, appPath: app.path, title: title, index: index))
            }
        }
        return result
    }

    static func item(_ window: OpenWindow) -> CommandBarItem {
        CommandBarItem(
            id: "window.\(window.pid).\(window.index).\(window.title)", source: .windows, title: window.title,
            subtitle: window.app, icon: .app(path: window.appPath), keywords: window.app,
            action: .window(pid: window.pid, title: window.title, index: window.index)
        )
    }

    /// Brings the window forward. The list may be seconds old, so it's found
    /// again by title, then by place.
    @concurrent
    static func raise(pid: Int32, title: String, index: Int) async {
        let windows = windows(of: pid)
        let match = windows.indices.first { $0 == index && attribute(windows[$0], kAXTitleAttribute) as? String == title }
            ?? windows.indices.first { attribute(windows[$0], kAXTitleAttribute) as? String == title }
        if let match {
            let window = windows[match]
            if attribute(window, kAXMinimizedAttribute) as? Bool == true {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        _ = await MainActor.run { NSRunningApplication(processIdentifier: pid)?.activate() }
    }

    private static func windows(of pid: Int32) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        return attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> Any? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
