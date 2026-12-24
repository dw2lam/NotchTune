import AppKit
import SwiftUI

/// A control with something behind it: a click does one thing, a force click
/// opens the rest. Holding it still or a right click does the same, for a
/// mouse and for a trackpad with force clicks turned off.
struct DeepPressModifier: ViewModifier {
    let click: () -> Void
    /// Nil where there's nothing behind it.
    let deep: (() -> Void)?
    @State private var isDown = false

    func body(content: Content) -> some View {
        content
            .opacity(isDown ? 0.7 : 1)
            .overlay { DeepPressArea(click: click, deep: deep, isDown: $isDown) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { click() }
            .accessibilityActions {
                if let deep { Button("Show Details", action: deep) }
            }
    }
}

extension View {
    func onDeepPress(_ deep: (() -> Void)?, click: @escaping () -> Void) -> some View {
        modifier(DeepPressModifier(click: click, deep: deep))
    }
}

/// SwiftUI has no force click on the Mac, so the press is read here.
private struct DeepPressArea: NSViewRepresentable {
    let click: () -> Void
    let deep: (() -> Void)?
    @Binding var isDown: Bool

    func makeNSView(context: Context) -> DeepPressView { DeepPressView() }

    func updateNSView(_ view: DeepPressView, context: Context) {
        view.click = click
        view.deep = deep
        view.onDown = { isDown = $0 }
    }
}

final class DeepPressView: NSView {
    var click: () -> Void = {}
    var deep: (() -> Void)? {
        didSet {
            // The trackpad's own second click, only where it does something.
            pressureConfiguration = NSPressureConfiguration(pressureBehavior: deep == nil ? .primaryClick : .primaryDeepClick)
        }
    }
    var onDown: (Bool) -> Void = { _ in }

    private var hold: DispatchWorkItem?
    /// This press has already opened what's behind: it isn't also a click.
    private var hasGoneDeep = false
    private(set) var isDown = false {
        didSet { if isDown != oldValue { onDown(isDown) } }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        hasGoneDeep = false
        guard !event.modifierFlags.contains(.control) else { return goDeep(byHand: true) }
        isDown = true
        NotchHaptics.play(.tabs)
        guard deep != nil else { return }
        let hold = DispatchWorkItem { [weak self] in self?.goDeep(byHand: true) }
        self.hold = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + HoldToEdit.duration, execute: hold)
    }

    override func pressureChange(with event: NSEvent) { pressed(stage: event.stage) }

    /// 1 for a click, 2 once it's pressed harder.
    func pressed(stage: Int) {
        if stage >= 2 { goDeep(byHand: false) }
    }

    override func mouseDragged(with event: NSEvent) {
        isDown = !hasGoneDeep && holds(event)
        if !isDown { cancelHold() }
    }

    override func mouseUp(with event: NSEvent) {
        cancelHold()
        isDown = false
        if !hasGoneDeep, holds(event) { click() }
        hasGoneDeep = false
    }

    override func rightMouseDown(with event: NSEvent) {
        hasGoneDeep = false
        goDeep(byHand: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cancelHold()
            isDown = false
        }
    }

    /// Once per press. `byHand`: the trackpad hasn't clicked for it itself.
    private func goDeep(byHand: Bool) {
        cancelHold()
        guard let deep, !hasGoneDeep else { return }
        hasGoneDeep = true
        isDown = false
        if byHand { NotchHaptics.play(.switches) }
        deep()
    }

    private func cancelHold() {
        hold?.cancel()
        hold = nil
    }

    private func holds(_ event: NSEvent) -> Bool { bounds.contains(convert(event.locationInWindow, from: nil)) }
}
