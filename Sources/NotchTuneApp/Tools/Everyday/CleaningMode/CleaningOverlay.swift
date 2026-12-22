import AppKit
import SwiftUI

/// The screen while the keyboard is locked: black everywhere, or a small
/// note at the bottom of each display. Never takes the keyboard focus.
@MainActor
final class CleaningOverlay {
    private var panels: [NSPanel] = []
    private var screens: NSObjectProtocol?
    private weak var controller: CleaningController?

    func show(_ controller: CleaningController) {
        self.controller = controller
        rebuild()
        guard screens == nil else { return }
        screens = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.rebuild() } }
    }

    func hide() {
        if let screens { NotificationCenter.default.removeObserver(screens) }
        screens = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
        controller = nil
    }

    private func rebuild() {
        guard let controller else { return }
        let style = controller.options.screen
        let frames = NSScreen.screens.map { Self.frame(style, on: $0.frame) }
        // Screen changes come in bursts; panels that still fit stay, so a
        // press on the button isn't lost.
        guard frames != panels.map(\.frame) else { return }
        // The new ones first: the screen never shows through between.
        let old = panels
        panels = frames.map { Self.makePanel(frame: $0, controller: controller) }
        panels.forEach { $0.orderFrontRegardless() }
        old.forEach { $0.orderOut(nil) }
    }

    static let noteSize = CGSize(width: 420, height: 64)

    static func frame(_ style: CleaningScreen, on screen: CGRect) -> CGRect {
        guard style == .note else { return screen }
        return CGRect(
            x: (screen.midX - noteSize.width / 2).rounded(), y: screen.minY + 96,
            width: noteSize.width, height: noteSize.height
        )
    }

    static func makePanel(frame: CGRect, controller: CleaningController) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        // Over the menu bar, the notch and full-screen apps.
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = FirstClickHost(rootView: AnyView(CleaningScreenView(controller: controller)))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.setFrame(frame, display: false)
        return panel
    }

    /// Takes the very first press, though the panel is never the key window.
    final class FirstClickHost: NSHostingView<AnyView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

struct CleaningScreenView: View {
    var controller: CleaningController

    var body: some View {
        switch controller.options.screen {
        case .black:
            ZStack {
                Color.black
                VStack(spacing: 18) {
                    CleaningHoldButton(controller: controller, size: 92)
                    VStack(spacing: 6) {
                        Text(controller.phase == .leaving ? "Unlocked" : "Keyboard locked")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Text("Hold to unlock, or press Escape 5 times.")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    CleaningEscapeDots(count: controller.escapes)
                    CleaningCountdown(controller: controller, prefix: "Unlocks by itself in ")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .ignoresSafeArea()
        case .note:
            HStack(spacing: 14) {
                CleaningHoldButton(controller: controller, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(controller.phase == .leaving ? "Unlocked" : "Keyboard locked")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        CleaningEscapeDots(count: controller.escapes)
                    }
                    Text("Hold to unlock, or press Escape 5 times.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
                CleaningCountdown(controller: controller)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(.leading, 12)
            .padding(.trailing, 18)
            .frame(width: CleaningOverlay.noteSize.width, height: CleaningOverlay.noteSize.height)
            .background(Capsule().fill(.black.opacity(0.92)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        }
    }
}

private struct CleaningHoldButton: View {
    var controller: CleaningController
    let size: CGFloat

    var body: some View {
        let isDone = controller.phase == .leaving
        let isFilled = controller.isHolding || isDone
        ZStack {
            Circle().fill(.white.opacity(isFilled ? 0.16 : 0.1))
            Circle().strokeBorder(.white.opacity(0.18), lineWidth: size * 0.045)
            Circle()
                .inset(by: size * 0.0225)
                .trim(from: 0, to: isFilled ? 1 : 0)
                .stroke(EverydayStyle.accent, style: StrokeStyle(lineWidth: size * 0.045, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(
                    isFilled ? .linear(duration: CleaningController.holdDuration) : .easeOut(duration: 0.2),
                    value: isFilled
                )
            Image(systemName: isDone ? "lock.open.fill" : "lock.fill")
                .font(.system(size: size * 0.34, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { _ in controller.press() }
                .onEnded { _ in controller.release() }
        )
        .accessibilityElement()
        .accessibilityLabel("Unlock the keyboard")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { controller.end() }
    }
}

private struct CleaningEscapeDots: View {
    let count: Int

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<CleaningUnlockCounter.threshold, id: \.self) { index in
                Circle()
                    .fill(index < count ? EverydayStyle.accent : .white.opacity(0.18))
                    .frame(width: 5, height: 5)
            }
        }
        .opacity(count > 0 ? 1 : 0)
        .accessibilityHidden(true)
    }
}

private struct CleaningCountdown: View {
    var controller: CleaningController
    var prefix = ""

    var body: some View {
        if let end = controller.endsAt {
            TimelineView(.periodic(from: end.addingTimeInterval(-3600), by: 1)) { _ in
                Text(prefix + TimerText.countdown(max(0, end.timeIntervalSince(controller.now))))
                    .monospacedDigit()
            }
        }
    }
}
