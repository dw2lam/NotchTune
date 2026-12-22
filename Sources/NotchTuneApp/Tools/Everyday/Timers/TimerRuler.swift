// Ported from Vorssaint (Sources/Vorssaint/UI/Notch/NotchTimerRuler.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

/// A minute ruler to drag, scroll, click or step with the arrow keys. An
/// AppKit slider underneath, so VoiceOver knows it as one.
struct TimerRuler: NSViewRepresentable {
    static let height: CGFloat = 40

    @Binding var minutes: Int
    let label: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TimerRulerControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 300, height: Self.height)
    }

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
        control.isEnabled = context.environment.isEnabled
        control.increasedContrast = context.environment.colorSchemeContrast == .increased
        control.setAccessibilityLabel(label)
        control.setAccessibilityValueDescription(TimerText.spoken(minutes * 60))
        control.needsDisplay = true
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: TimerRuler
        init(_ parent: TimerRuler) { self.parent = parent }

        @objc func changed(_ sender: NSSlider) {
            guard parent.minutes != sender.integerValue else { return }
            parent.minutes = sender.integerValue
            NotchHaptics.play(.buttons)
        }
    }
}

final class TimerRulerControl: NSSlider {
    var increasedContrast = false
    private var drag: (x: CGFloat, value: Double)?
    private var didDrag = false
    private var showsKeyboardFocus = false
    private var scrollValue: Double?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }

    private var selectionX: CGFloat {
        bounds.minX + TimerRulerScale.selectionX(selected: integerValue, width: bounds.width)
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
        drag = (convert(event.locationInWindow, from: nil).x, doubleValue)
        scrollValue = nil
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, let previous = drag else { return }
        let x = convert(event.locationInWindow, from: nil).x
        let value = TimerRulerScale.moving(previous.value, by: x - previous.x)
        drag = (x, value)
        didDrag = true
        select(value)
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, drag != nil else { drag = nil; return }
        if !didDrag {
            let offset = convert(event.locationInWindow, from: nil).x - selectionX
            select(TimerRulerScale.moving(doubleValue, by: -offset))
        }
        drag = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard isEnabled, drag == nil else { return }
        let isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        // A trackpad's up and down still scrolls the tab under the ruler.
        guard isSideways || !event.hasPreciseScrollingDeltas else { return super.scrollWheel(with: event) }
        if event.phase.contains(.began) { scrollValue = nil }
        let delta = isSideways ? event.scrollingDeltaX : event.scrollingDeltaY
        let points = delta * (event.hasPreciseScrollingDeltas ? 1 : TimerRulerScale.spacing)
        let value = TimerRulerScale.moving(scrollValue ?? doubleValue, by: points)
        scrollValue = value
        select(value)
        if !event.hasPreciseScrollingDeltas || event.phase.contains(.ended) || event.phase.contains(.cancelled)
            || event.momentumPhase.contains(.ended) { scrollValue = nil }
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, event.modifierFlags.isDisjoint(with: [.command, .control]) else {
            return super.keyDown(with: event)
        }
        scrollValue = nil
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
        scrollValue = nil
        select(number.doubleValue)
    }

    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }

    private func step(_ minutes: Double) -> Bool {
        guard isEnabled else { return false }
        scrollValue = nil
        select(doubleValue + minutes)
        return true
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

    override func draw(_ dirtyRect: NSRect) {
        let edgeFade = max(1, bounds.width * 0.1)
        let selectionX = self.selectionX
        let paper = NSColor(EverydayStyle.paper(1))
        let accent = NSColor(EverydayStyle.accent)
        let alpha = isEnabled ? 1 : 0.4
        for minute in TimerRulerScale.range {
            let x = selectionX + TimerRulerScale.offset(of: minute, selected: integerValue)
            guard x >= bounds.minX - 16, x <= bounds.maxX + 16 else { continue }
            let isSelected = minute == integerValue
            let fade = isSelected ? 1 : min(1, max(0, min(x - bounds.minX, bounds.maxX - x) / edgeFade))
            let isMajor = minute.isMultiple(of: 5)
            let strength = isSelected ? 1 : (isMajor ? 0.5 : 0.22) * (increasedContrast ? 1.7 : 1)
            let color = (isSelected ? accent : paper).withAlphaComponent(fade * strength * alpha)
            let height: CGFloat = isSelected ? 22 : isMajor ? 14 : 9
            color.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: x - 1, y: bounds.maxY - height - 1, width: 2, height: height),
                xRadius: 1, yRadius: 1
            ).fill()
            // The chosen minute is already in the field beside the ruler;
            // round labels too close to it would collide with its tick.
            guard minute.isMultiple(of: 15) || minute == 5 || minute == 10 else { continue }
            let title = NSAttributedString(string: TimerRulerScale.label(minute), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: (isSelected ? accent : paper).withAlphaComponent(fade * (isSelected ? 1 : 0.5) * alpha),
            ])
            let size = title.size()
            title.draw(at: NSPoint(x: x - size.width / 2, y: 0))
        }
        if window?.firstResponder === self, showsKeyboardFocus {
            accent.withAlphaComponent(0.8).setStroke()
            let focus = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            focus.lineWidth = 1
            focus.stroke()
        }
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
