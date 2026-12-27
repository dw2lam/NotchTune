// Ported from Vorssaint (Sources/Vorssaint/UI/Notch/NotchTimerRuler.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

/// A minute wheel to drag, scroll, click or step with the arrow keys.
struct TimerRuler: View {
    static let height: CGFloat = 40

    @Binding var minutes: Int
    let label: String

    /// Where it is between two minutes, while it's being turned.
    @State private var turning: Double?
    @State private var isHeld = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimerDial(value: (turning ?? Double(minutes)) * 60, scale: .minutes, isHeld: isHeld, clicks: true)
            // In the hand it's where the hand is; let go, it settles.
            .animation(reduceMotion || turning != nil ? nil : NotchMotion.wheel, value: turning)
            .animation(reduceMotion || turning != nil ? nil : NotchMotion.wheel, value: minutes)
            .opacity(isEnabled ? 1 : 0.4)
            .overlay {
                TimerRulerInput(minutes: $minutes, label: label) { position, isHeld in
                    turning = position
                    if self.isHeld != isHeld { self.isHeld = isHeld }
                }
            }
            .frame(height: Self.height)
    }
}

/// An AppKit slider over the wheel, so VoiceOver knows it as one.
private struct TimerRulerInput: NSViewRepresentable {
    @Binding var minutes: Int
    let label: String
    let onTurn: @MainActor (_ position: Double?, _ isHeld: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TimerRulerControl {
        let control = TimerRulerControl()
        control.focusRingType = .none
        control.minValue = Double(TimerRulerScale.range.lowerBound)
        control.maxValue = Double(TimerRulerScale.range.upperBound)
        control.altIncrementValue = 1
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        return control
    }

    func updateNSView(_ control: TimerRulerControl, context: Context) {
        context.coordinator.parent = self
        control.synchronize(minutes: minutes)
        control.onTurn = onTurn
        control.isEnabled = context.environment.isEnabled
        control.setAccessibilityLabel(label)
        control.setAccessibilityValueDescription(TimerText.spoken(minutes * 60))
    }

    /// The whole wheel takes the hand; a slider alone is as tall as its knob.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TimerRulerControl, context: Context) -> CGSize? {
        CGSize(width: proposal.replacingUnspecifiedDimensions(by: CGSize(width: 300, height: 0)).width, height: TimerRuler.height)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: TimerRulerInput
        init(_ parent: TimerRulerInput) { self.parent = parent }

        @objc func changed(_ sender: NSSlider) {
            guard parent.minutes != sender.integerValue else { return }
            parent.minutes = sender.integerValue
            // As firm as it gets from an hour up.
            NotchHaptics.tick(at: Double(parent.minutes) / 60, isLight: !parent.minutes.isMultiple(of: TimerDialScale.minutes.major))
        }
    }
}

final class TimerRulerControl: NSSlider {
    /// Where the wheel is as it's turned, and whether it's held; nil once
    /// it's let go.
    var onTurn: (@MainActor (Double?, Bool) -> Void)?
    private var drag: (along: CGFloat, value: Double)?
    private var didDrag = false
    private var showsKeyboardFocus = false
    private var scrollValue: Double?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    /// A slider's own margins would push it past the wheel it lies on.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    /// How far along the rim, from the needle, the pointer is.
    private func along(_ event: NSEvent) -> CGFloat {
        TimerWheel(width: bounds.width, spacing: TimerRulerScale.spacing).along(convert(event.locationInWindow, from: nil).x - bounds.midX)
    }

    func synchronize(minutes: Int) {
        let bounded = TimerRulerScale.minute(Double(minutes))
        guard integerValue != bounded else { return }
        integerValue = bounded
        drag = nil
        scrollValue = nil
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeKey()
        window?.makeFirstResponder(self)
        showsKeyboardFocus = false
        needsDisplay = true
        drag = (along(event), doubleValue)
        scrollValue = nil
        didDrag = false
        onTurn?(nil, true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, let previous = drag else { return }
        let along = along(event)
        let value = TimerRulerScale.moving(previous.value, by: along - previous.along)
        drag = (along, value)
        didDrag = true
        select(value)
        onTurn?(value, true)
    }

    override func mouseUp(with event: NSEvent) {
        onTurn?(nil, false)
        guard isEnabled, drag != nil else { drag = nil; return }
        if !didDrag { select(TimerRulerScale.moving(doubleValue, by: -along(event))) }
        drag = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard isEnabled, drag == nil else { return }
        // The last event of a swipe goes nowhere, so it has no direction.
        if !event.phase.isDisjoint(with: [.ended, .cancelled]) || !event.momentumPhase.isDisjoint(with: [.ended, .cancelled]) {
            // Momentum may still follow, from where it is.
            if event.phase.isEmpty { scrollValue = nil }
            onTurn?(nil, false)
        }
        let isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        // A trackpad's up and down still scrolls the tab under the ruler.
        guard isSideways || !event.hasPreciseScrollingDeltas else { return super.scrollWheel(with: event) }
        if event.phase.contains(.began) { scrollValue = nil }
        let delta = isSideways ? event.scrollingDeltaX : event.scrollingDeltaY
        let points = delta * (event.hasPreciseScrollingDeltas ? 1 : TimerRulerScale.spacing)
        let value = TimerRulerScale.moving(scrollValue ?? doubleValue, by: points)
        scrollValue = value
        select(value)
        // One that doesn't say when it ends is over at once.
        let hasEnded = !event.hasPreciseScrollingDeltas || !event.phase.isDisjoint(with: [.ended, .cancelled])
            || !event.momentumPhase.isDisjoint(with: [.ended, .cancelled]) || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if hasEnded, event.phase.isEmpty { scrollValue = nil }
        onTurn?(hasEnded ? nil : value, false)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, event.modifierFlags.isDisjoint(with: [.command, .control]) else {
            return super.keyDown(with: event)
        }
        letGo()
        showsKeyboardFocus = true
        needsDisplay = true
        switch event.keyCode {
        case 123, 125: select(doubleValue - 1)
        case 124, 126: select(doubleValue + 1)
        case 115: select(minValue)
        case 119: select(maxValue)
        default: super.keyDown(with: event)
        }
    }

    override func setAccessibilityValue(_ value: Any?) {
        guard let number = value as? NSNumber, number.doubleValue.isFinite else { return }
        letGo()
        select(number.doubleValue)
    }

    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }

    private func step(_ minutes: Double) -> Bool {
        guard isEnabled else { return false }
        letGo()
        select(doubleValue + minutes)
        return true
    }

    /// Whatever it was turned by before, the wheel shows the minute again.
    private func letGo() {
        scrollValue = nil
        onTurn?(nil, false)
    }

    private func select(_ value: Double) {
        guard isEnabled else { return }
        let minute = TimerRulerScale.minute(value)
        guard integerValue != minute else { return }
        integerValue = minute
        setAccessibilityValueDescription(TimerText.spoken(minute * 60))
        needsDisplay = true
        sendAction(action, to: target)
    }

    /// The wheel under it is drawn by `TimerDial`.
    override func draw(_ dirtyRect: NSRect) {
        guard window?.firstResponder === self, showsKeyboardFocus else { return }
        NSColor(EverydayStyle.accent).withAlphaComponent(0.8).setStroke()
        let focus = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        focus.lineWidth = 1
        focus.stroke()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        showsKeyboardFocus = accepted
        needsDisplay = true
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        needsDisplay = true
        return accepted
    }
}
