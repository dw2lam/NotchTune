import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "Add" for a ring or the quick panel: an app, a file, a link, a tool and,
/// for rings, keys, media and another ring.
struct LaunchAddMenu: View {
    let title: String
    var tiles: [ToolTile] = []
    /// Other rings, for a slice that opens one.
    var rings: [(id: UUID, name: String)] = []
    /// Keys and media keys, which only rings offer.
    var hasKeys = false
    let add: ([LaunchTarget]) -> Void

    var body: some View {
        Menu(title) {
            Button("App…") { choose(apps: true) }
            Button("File or Folder…") { choose(apps: false) }
            Button("Link") { add([LaunchTarget(kind: .url, value: "https://example.com")]) }
            if hasKeys {
                Button("Key Press") { add([LaunchTarget(kind: .keys, keys: ToolShortcut(keyCode: 49, modifiers: [.command]))]) }
                Menu("Music") {
                    ForEach(LaunchMediaKey.allCases, id: \.self) { key in
                        Button(key.title) { add([LaunchTarget(kind: .media, value: key.rawValue)]) }
                    }
                }
            }
            if !tiles.isEmpty {
                Menu("Tool") {
                    ForEach(tiles) { tile in
                        Button(tile.title) { add([LaunchTarget(kind: .tile, value: tile.id)]) }
                    }
                }
            }
            if !rings.isEmpty {
                Menu("Another Ring") {
                    ForEach(rings, id: \.id) { ring in
                        Button(ring.name) { add([LaunchTarget(kind: .ring, value: ring.id.uuidString)]) }
                    }
                }
            }
        }
        .fixedSize()
    }

    private func choose(apps: Bool) { Self.choose(apps: apps, add: add) }

    @MainActor
    static func choose(apps: Bool, add: ([LaunchTarget]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = !apps
        panel.prompt = "Add"
        if apps {
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
        }
        // From a floating panel NotchTune isn't the active app yet.
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        add(panel.urls.compactMap(LaunchTarget.url))
    }
}
