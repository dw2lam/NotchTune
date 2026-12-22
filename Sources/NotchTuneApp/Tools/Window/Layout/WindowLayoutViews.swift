import AppKit
import SwiftUI

/// A small screen with the part a layout fills.
struct LayoutGlyph: View {
    let action: LayoutAction
    var width: CGFloat = 34

    var body: some View {
        let height = (width * 0.64).rounded()
        let screen = RoundedRectangle(cornerRadius: width * 0.13, style: .continuous)
        ZStack(alignment: .topLeading) {
            screen.strokeBorder(.primary.opacity(0.45), lineWidth: 1)
            if let part = action.part ?? (action == .center ? CGRect(x: 0.22, y: 0.2, width: 0.56, height: 0.6) : nil) {
                let inset: CGFloat = 2.5
                let area = CGSize(width: width - inset * 2, height: height - inset * 2)
                let gap: CGFloat = 0.5
                RoundedRectangle(cornerRadius: width * 0.06, style: .continuous)
                    .fill(.primary.opacity(0.9))
                    .frame(width: max(2, part.width * area.width - gap * 2), height: max(2, part.height * area.height - gap * 2))
                    .offset(x: inset + part.minX * area.width + gap, y: inset + part.minY * area.height + gap)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: width * 0.32, weight: .bold))
                    .foregroundStyle(.primary.opacity(0.9))
                    .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch action {
        case .nextDisplay: "arrow.right"
        case .previousDisplay: "arrow.left"
        case .maximizeHeight: "arrow.up.and.down"
        case .larger: "plus"
        case .smaller: "minus"
        default: "arrow.uturn.backward"
        }
    }
}

/// A small screen cut into columns.
struct ColumnsGlyph: View {
    let count: Int
    var width: CGFloat = 34

    var body: some View {
        let height = (width * 0.64).rounded()
        HStack(spacing: 1.5) {
            ForEach(0..<count, id: \.self) { _ in
                RoundedRectangle(cornerRadius: width * 0.04, style: .continuous).fill(.primary.opacity(0.9))
            }
        }
        .padding(3)
        .frame(width: width, height: height)
        .overlay(RoundedRectangle(cornerRadius: width * 0.13, style: .continuous).strokeBorder(.primary.opacity(0.45), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

// MARK: - Picker

@MainActor
protocol LayoutPickerPresenting: AnyObject {
    func show(app: RunningApp, hasDisplays: Bool, canRestore: Bool, choose: @escaping @MainActor (LayoutAction) -> Void)
    func hide()
}

/// Floats under the notch until a layout is picked, Esc is pressed or
/// something else is clicked.
@MainActor
final class LayoutPickerPanel: LayoutPickerPresenting {
    private var panel: WindowPanel?
    private var monitor: Any?

    func show(app: RunningApp, hasDisplays: Bool, canRestore: Bool, choose: @escaping @MainActor (LayoutAction) -> Void) {
        hide()
        let panel = WindowPanel(level: .statusBar, takesKeys: true)
        let size = panel.setView(LayoutPickerView(
            appName: app.name, icon: NSRunningApplication(processIdentifier: app.pid)?.icon,
            hasDisplays: hasDisplays, canRestore: canRestore
        ) { [weak self] action in
            self?.hide()
            choose(action)
        })
        panel.onCancel = { [weak self] in self?.hide() }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        panel.setFrame(
            CGRect(x: (area.midX - size.width / 2).rounded(), y: area.maxY - size.height - 14, width: size.width, height: size.height),
            display: true
        )
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    func hide() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

struct LayoutPickerView: View {
    let appName: String
    var icon: NSImage?
    var hasDisplays = false
    var canRestore = false
    let choose: (LayoutAction) -> Void

    private var rows: [[LayoutAction]] {
        [
            [.leftHalf, .rightHalf, .topHalf, .bottomHalf],
            [.topLeft, .topRight, .bottomLeft, .bottomRight],
            [.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds],
            [.firstFourth, .secondFourth, .thirdFourth, .lastFourth, .centerHalf],
            [.maximize, .almostMaximize, .center] + (hasDisplays ? [.previousDisplay, .nextDisplay] : [])
                + (canRestore ? [.restore] : []),
        ]
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18).accessibilityHidden(true)
                }
                Text("Arrange \(appName)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.85))
                    .lineLimit(1)
            }
            VStack(spacing: 6) {
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: 6) {
                        ForEach(row) { action in
                            LayoutPickerButton(action: action) { choose(action) }
                        }
                    }
                }
            }
        }
        .padding(16)
        .fixedSize()
        .background(WindowPanelSurface())
        .foregroundStyle(V6Palette.paper)
    }
}

private struct LayoutPickerButton: View {
    let action: LayoutAction
    let run: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: run) {
            LayoutGlyph(action: action, width: 38)
                .padding(9)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(V6Palette.paper.opacity(isHovered ? 0.16 : 0.06))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help(action.title)
        .accessibilityLabel(action.title)
    }
}

// MARK: - Snap preview

@MainActor
final class SnapPreviewPanel: SnapPreviewPresenting {
    private var panel: WindowPanel?

    func show(_ frame: CGRect) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        let target = frame.flipped(top: top)
        let panel = panel ?? WindowPanel(level: .floating, ignoresMouse: true, hasShadow: false)
        if self.panel == nil {
            panel.setView(SnapPreviewView())
            self.panel = panel
        }
        let animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if panel.isVisible, animates {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
            return
        }
        panel.setFrame(target, display: true)
        panel.alphaValue = animates ? 0 : 1
        panel.orderFrontRegardless()
        if animates {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

struct SnapPreviewView: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        shape.fill(Color.black.opacity(0.28))
            .overlay(shape.fill(V6Palette.paper.opacity(0.14)))
            .overlay(shape.strokeBorder(V6Palette.paper.opacity(0.7), lineWidth: 1.5))
            .padding(5)
            .accessibilityHidden(true)
    }
}
