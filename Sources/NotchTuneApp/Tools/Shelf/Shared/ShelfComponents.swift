import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The pieces every Shelf card is built from, so the tab reads as one page:
// 28 pt rows with a tile at the leading edge, quiet details at the trailing
// one, and actions that appear under the pointer in the same place.

private struct ShelfRevealsActionsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Draws rows as if the pointer were on them, for offscreen renders.
    var shelfRevealsActions: Bool {
        get { self[ShelfRevealsActionsKey.self] }
        set { self[ShelfRevealsActionsKey.self] = newValue }
    }
}

enum ShelfInk {
    static let title = V6Palette.paper.opacity(0.92)
    static let detail = V6Palette.paper.opacity(0.48)
    static let glyph = V6Palette.paper.opacity(0.7)
    static let well = V6Palette.paper.opacity(0.07)
    static let hover = V6Palette.paper.opacity(0.06)
}

/// A small glyph button. `isOn` lights it.
struct ShelfIconButton: View {
    let symbol: String
    let label: String
    var isOn = false
    var tint: Color?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint ?? V6Palette.paper.opacity(isOn || isHovered ? 0.95 : 0.55))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(V6Palette.paper.opacity(isOn ? 0.16 : (isHovered ? 0.1 : 0)))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A pill that opens or does something in a card.
struct ShelfPillButton: View {
    let title: String
    var symbol: String?
    var isProminent = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)) }
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(isProminent ? V6Palette.ink : V6Palette.paper.opacity(0.9))
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Capsule().fill(V6Palette.paper.opacity(isProminent ? 0.9 : (isHovered ? 0.18 : 0.11))))
            .contentShape(Capsule())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
    }
}

struct ShelfSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(ShelfInk.detail)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(V6Palette.paper.opacity(0.38)))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(V6Palette.paper)
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(ShelfInk.detail)
                }
                .buttonStyle(NotchPlainButtonStyle())
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(V6Palette.paper.opacity(0.06)))
    }
}

/// The square at a row's leading edge: a glyph, a colour or a picture.
struct ShelfTile<Content: View>: View {
    var size: CGFloat = 28
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        content()
            .frame(width: size, height: size)
            .background(shape.fill(ShelfInk.well))
            .clipShape(shape)
            .overlay(shape.strokeBorder(V6Palette.paper.opacity(0.08), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

struct ShelfGlyph: View {
    let symbol: String
    var tint: Color = ShelfInk.glyph

    var body: some View {
        Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(tint)
    }
}

/// One line of a list. The details at the end give way to `actions` under
/// the pointer, and to VoiceOver as named actions.
struct ShelfRow<Leading: View, Detail: View, Actions: View>: View {
    let title: String
    var subtitle: String?
    var isTitleMonospaced = false
    let hint: String
    /// Takes over the row's clicks, for a row that can be dragged out.
    var cover: ShelfDragSource?
    /// 0…1 draws a bar under the title.
    var progress: Double?
    let action: () -> Void
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let actions: () -> Actions
    @State private var isHovered = false
    @Environment(\.shelfRevealsActions) private var revealsActions

    var body: some View {
        let showsActions = isHovered || revealsActions
        HStack(spacing: 10) {
            Button(action: action) {
                HStack(spacing: 10) {
                    leading()
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12, weight: .medium, design: isTitleMonospaced ? .monospaced : .default))
                            .foregroundStyle(ShelfInk.title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let progress { ShelfProgressBar(value: progress).padding(.vertical, 3) }
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(ShelfInk.detail)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(NotchPlainButtonStyle())
            .overlay { if let cover { cover } }
            .accessibilityElement(children: .combine)
            .accessibilityHint(hint)
            .accessibilityActions(actions)
            // Laid out in both states, so nothing shifts under the pointer.
            ZStack(alignment: .trailing) {
                HStack(spacing: 6, content: detail)
                    .opacity(showsActions ? 0 : 1)
                    .accessibilityHidden(showsActions)
                HStack(spacing: 2, content: actions)
                    .opacity(showsActions ? 1 : 0)
                    .allowsHitTesting(showsActions)
            }
            .fixedSize()
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(showsActions ? ShelfInk.hover : .clear)
        )
        .padding(.horizontal, -6)
        .onHover { isHovered = $0 }
    }
}

struct ShelfProgressBar: View {
    let value: Double

    var body: some View {
        Capsule().fill(V6Palette.paper.opacity(0.12))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule().fill(IslandDesignPalette.Status.running)
                        .frame(width: max(3, geometry.size.width * min(1, max(0, value))))
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
    }
}

struct ShelfDetailText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(ShelfInk.detail)
    }
}

/// What a card says when it has nothing to show, or needs something.
struct ShelfNote: View {
    let text: String
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(V6Palette.paper.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let button { ShelfPillButton(title: button, action: action) }
        }
        .frame(minHeight: 24)
    }
}

/// Asks once more, in place, before something is deleted.
struct ShelfConfirmBar: View {
    let question: String
    let confirm: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(question).font(.system(size: 11.5, weight: .medium)).foregroundStyle(ShelfInk.title)
            Spacer(minLength: 8)
            ShelfPillButton(title: "Cancel", action: onCancel)
            ShelfPillButton(title: confirm, isProminent: true, action: onConfirm)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(V6Palette.paper.opacity(0.07)))
    }
}

/// "Show 12 more" / "Show less" under a list.
struct ShelfMoreButton: View {
    let hidden: Int
    @Binding var isExpanded: Bool

    /// How many rows a short list has. The button takes as much room as the
    /// one row it would be hiding, so that row is shown instead.
    static func rows(_ limit: Int, of count: Int) -> Int { count == limit + 1 ? count : limit }

    var body: some View {
        if hidden > 0 || isExpanded {
            Button {
                withAnimation(.smooth(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(isExpanded ? "Show less" : "Show \(hidden) more")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ShelfInk.detail)
                .frame(maxWidth: .infinity, minHeight: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(NotchPlainButtonStyle())
        }
    }
}

/// Children left to right, wrapping.
struct ShelfFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let origins = arrange(subviews, width: bounds.width).origins
        for (view, origin) in zip(subviews, origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += line + spacing
                line = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + line), origins)
    }
}

enum ShelfText {
    /// "now", "4m", "2h", "3d"
    static func age(of date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86400: return "\(Int(seconds / 3600))h"
        default: return "\(Int(seconds / 86400))d"
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// The first line with something on it, spaces tidied.
    static func firstLine(_ text: String, limit: Int = 160) -> String {
        let start = text.drop { $0.isWhitespace || $0.isNewline }
        let line = start.prefix(limit * 2).prefix { !$0.isNewline }
        return String(line.replacing("\t", with: " ").prefix(limit))
    }

    /// A web address the way browsers show it: "example.com/page".
    static func link(_ text: String) -> String {
        var link = firstLine(text)[...]
        for start in ["https://", "http://"] where link.lowercased().hasPrefix(start) { link = link.dropFirst(start.count) }
        if link.lowercased().hasPrefix("www.") { link = link.dropFirst(4) }
        if link.hasSuffix("/") { link = link.dropLast() }
        return link.isEmpty ? firstLine(text) : String(link)
    }
}

/// Finder's icons, kept so scrolling never asks for one twice.
@MainActor
enum ShelfFileIcon {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    static func icon(forPath path: String) -> NSImage {
        cached(path) { NSWorkspace.shared.icon(forFile: path) }
    }

    /// For a file that isn't there yet.
    static func icon(forKind pathExtension: String) -> NSImage {
        cached("." + pathExtension.lowercased()) {
            NSWorkspace.shared.icon(for: UTType(filenameExtension: pathExtension) ?? .data)
        }
    }

    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let known = cache.object(forKey: key as NSString) { return known }
        let icon = make()
        cache.setObject(icon, forKey: key as NSString)
        return icon
    }
}

// MARK: Settings

/// Apps a feature leaves alone: a menu of what's running, or any app.
struct ShelfAppListRow: View {
    let title: String
    let subtitle: String
    @Binding var apps: [String]

    var body: some View {
        SettingsStackedRow(title, subtitle: subtitle) {
            ShelfFlowLayout(spacing: 6) {
                ForEach(apps, id: \.self) { app in
                    HStack(spacing: 5) {
                        if let icon = Self.icon(app) {
                            Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                        }
                        Text(Self.name(app)).lineLimit(1)
                        Button { apps.removeAll { $0 == app } } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Remove \(Self.name(app))")
                    }
                    .font(.system(size: 11.5))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Capsule().fill(SettingsTheme.paper.opacity(0.08)))
                }
                Menu {
                    ForEach(Self.running().filter { !apps.contains($0) }, id: \.self) { app in
                        Button(Self.name(app)) { add(app) }
                    }
                    Divider()
                    Button("Choose…", action: choose)
                } label: {
                    Label("Add App", systemImage: "plus").font(.system(size: 11.5, weight: .medium))
                }
                .fixedSize()
            }
        }
    }

    private func add(_ app: String) {
        if !apps.contains(app) { apps.append(app) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.forEach(add)
    }

    private static func running() -> [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap(\.bundleIdentifier)
            .sorted { name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending }
    }

    static func name(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return knownNames[bundleID] ?? bundleID
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func icon(_ bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// Password managers excluded from the start, by name even when they
    /// aren't installed.
    static let knownNames: [String: String] = [
        "com.apple.Passwords": "Passwords",
        "com.apple.keychainaccess": "Keychain Access",
        "com.1password.1password": "1Password",
        "com.bitwarden.desktop": "Bitwarden",
        "org.keepassxc.keepassxc": "KeePassXC",
        "com.dashlane.dashlanephonefinal": "Dashlane",
        "me.proton.pass.electron": "Proton Pass",
    ]
}
