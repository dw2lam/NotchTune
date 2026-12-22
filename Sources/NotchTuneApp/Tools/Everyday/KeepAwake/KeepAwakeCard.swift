import SwiftUI

/// Keep Awake in the Tools tab: one row to start, then one to follow and
/// end the session.
struct KeepAwakeCard: View {
    static let lengths = [15, 30, 60, 120, 240]

    var controller: KeepAwakeController
    var isLive: Bool
    var openSettings: () -> Void

    private enum Asking { case until, lid }
    @State private var asking: Asking?
    @State private var untilDraft = ""
    @State private var untilMinutes = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(controller: KeepAwakeController, isLive: Bool, asksUntil: Bool = false, asksLid: Bool = false,
         openSettings: @escaping () -> Void = {}) {
        self.controller = controller
        self.isLive = isLive
        self.openSettings = openSettings
        _asking = State(initialValue: asksLid ? .lid : asksUntil ? .until : nil)
        if asksUntil {
            let minutes = KeepAwakeMath.suggestedEnd(after: controller.now)
            _untilMinutes = State(initialValue: minutes)
            _untilDraft = State(initialValue: Self.clock(minutes))
        }
    }

    private var options: KeepAwakeOptions { controller.options }

    var body: some View {
        ToolCard("Keep Awake", symbol: controller.isAwake ? "cup.and.saucer.fill" : "cup.and.saucer") {
            HStack(spacing: 0) { status }.frame(height: 20)
        } content: {
            Group {
                if controller.lid.state == .needsRepair {
                    EverydayPrompt(
                        symbol: "exclamationmark.triangle.fill", title: "Sleep with the lid closed is still off",
                        detail: controller.lid.problem ?? "An earlier session couldn't turn it back on.",
                        dismissTitle: "Ignore", actionTitle: "Turn On…",
                        onDismiss: controller.lid.dismissRepair, onAction: { Task { await controller.lid.repair() } }
                    )
                } else if asking == .lid {
                    EverydayPrompt(
                        symbol: "laptopcomputer", title: "Keep going with the lid closed?",
                        detail: "macOS asks for your password once. It can run hot in a bag.",
                        actionTitle: "Allow…",
                        onDismiss: { asking = nil },
                        onAction: { asking = nil; Task { await controller.allowLidClosed() } }
                    )
                } else if controller.session != nil {
                    running
                } else if asking == .until {
                    until
                } else {
                    choices
                }
            }
            .frame(minHeight: EverydayStyle.controlHeight)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: asking)
        .onChange(of: controller.session == nil) { asking = nil }
    }

    // MARK: Status

    @ViewBuilder
    private var status: some View {
        if let session = controller.session {
            if let end = session.end, isLive {
                TimelineView(.periodic(from: KeepAwakeMath.tickStart(until: end, now: controller.now), by: 60)) { _ in
                    statusText(session)
                }
            } else {
                statusText(session)
            }
        } else if let message = controller.message {
            text(message, color: EverydayStyle.accent)
        } else if !options.usableRules.isEmpty {
            text("Starts by itself " + Self.describe(options.usableRules, all: options.requiresAll))
        }
    }

    private func statusText(_ session: KeepAwakeController.Session) -> some View {
        let line: String
        if session.isPaused {
            line = "Paused while the screen is locked"
        } else if let rules = session.rules {
            line = "On " + Self.describe(rules, all: false)
        } else if let end = session.end {
            line = "\(KeepAwakeMath.left(until: end, now: controller.now)) left, until "
                + end.formatted(date: .omitted, time: .shortened)
        } else {
            line = "On until you end it"
        }
        return text(line, color: EverydayStyle.accent)
    }

    private func text(_ line: String, color: Color = EverydayStyle.paper(0.5)) -> some View {
        Text(line)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .help(line)
    }

    /// "while agents work or it's plugged in".
    static func describe(_ rules: Set<KeepAwakeRule>, all: Bool) -> String {
        let names = KeepAwakeRule.allCases.filter(rules.contains).map { rule in
            switch rule {
            case .agents: "agents work"
            case .apps: "a chosen app is open"
            case .power: "it's plugged in"
            case .display: "a display is connected"
            }
        }
        return "while " + names.formatted(.list(type: all ? .and : .or).locale(Locale(identifier: "en_US")))
    }

    // MARK: Rows

    private var choices: some View {
        HStack(spacing: 6) {
            ForEach(Self.lengths, id: \.self) { minutes in
                EverydayChip(
                    title: TimerText.short(minutes * 60), help: "Keep awake for \(TimerText.spoken(minutes * 60))"
                ) { controller.start(minutes: minutes) }
            }
            EverydayChip(title: "No limit", symbol: "infinity", help: "Keep awake until you end it") {
                controller.start(minutes: 0)
            }
            EverydayChip(title: "Until…", symbol: "clock", help: "Keep awake until a time") {
                untilMinutes = KeepAwakeMath.suggestedEnd(after: controller.now)
                untilDraft = Self.clock(untilMinutes)
                asking = .until
            }
            Spacer(minLength: 0)
            lidButton
            displayButton
            EverydayIconButton(symbol: "slider.horizontal.3", help: "Keep Awake options", action: openSettings)
        }
    }

    private var running: some View {
        HStack(spacing: 6) {
            EverydayChip(title: "End", symbol: "stop.fill", look: .prominent, help: "Let the Mac sleep again") {
                controller.end()
            }
            if controller.session?.end != nil {
                EverydayChip(title: "+15m", help: "Add 15 minutes") { controller.extend(minutes: 15) }
                EverydayChip(title: "+1h", help: "Add an hour") { controller.extend(minutes: 60) }
            }
            if let line = lidLine {
                text(line).padding(.leading, 6)
            }
            Spacer(minLength: 0)
            lidButton
            displayButton
            EverydayIconButton(symbol: "slider.horizontal.3", help: "Keep Awake options", action: openSettings)
        }
    }

    private var lidLine: String? {
        switch controller.lid.state {
        case .off: controller.lid.problem
        case .starting: "Turning lid sleep off…"
        case .on: "Lid can be closed"
        case .restoring: controller.worksLidClosed ? nil : "Turning lid sleep back on…"
        case .needsRepair: nil
        }
    }

    /// For this session and every other, like the display's.
    @ViewBuilder
    private var lidButton: some View {
        if controller.lid.isAvailable {
            let isOn = controller.worksLidClosed
            EverydayIconButton(
                symbol: "laptopcomputer",
                help: isOn ? "Works with the lid closed. Click to let it sleep." : "Sleeps when the lid closes. Click to keep going.",
                isOn: isOn
            ) {
                if isOn {
                    options.worksLidClosed = false
                } else if controller.lid.isAllowed {
                    options.worksLidClosed = true
                } else {
                    asking = .lid
                }
            }
            .disabled(controller.lid.isAsking)
        }
    }

    /// The switch for whichever kind of session is on (or would be next).
    private var displayButton: some View {
        let isAutomatic = controller.session?.isAutomatic ?? false
        let isOn = isAutomatic ? options.rulesKeepDisplayOn : options.keepsDisplayOn
        return EverydayIconButton(
            symbol: isOn ? "sun.max.fill" : "moon.fill",
            help: isOn ? "Display stays on. Click to let it sleep." : "Display may sleep. Click to keep it on.",
            isOn: isOn
        ) {
            if isAutomatic { options.rulesKeepDisplayOn.toggle() } else { options.keepsDisplayOn.toggle() }
        }
    }

    // MARK: Until a time

    private var until: some View {
        HStack(spacing: 6) {
            text("Until")
            EverydayIconButton(symbol: "minus", help: "15 minutes earlier", size: 22) { step(-15) }
            TextField("5:30 PM", text: $untilDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .medium))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .foregroundStyle(EverydayStyle.paper(0.95))
                .frame(width: 84)
                .onSubmit(startUntil)
                .help("Type a time, like 5:30 PM or 17:30")
                .accessibilityLabel("End time")
            EverydayIconButton(symbol: "plus", help: "15 minutes later", size: 22) { step(15) }
            if let end = KeepAwakeMath.next(minutesOfDay: typedMinutes ?? untilMinutes, after: controller.now) {
                text("\(KeepAwakeMath.left(until: end, now: controller.now)) from now").padding(.leading, 4)
            }
            Spacer(minLength: 0)
            EverydayChip(title: "Cancel") { asking = nil }
            EverydayChip(title: "Start", look: .prominent, action: startUntil)
        }
    }

    private var typedMinutes: Int? { KeepAwakeMath.minutesOfDay(from: untilDraft, now: controller.now) }

    private func step(_ minutes: Int) {
        let current = typedMinutes ?? untilMinutes
        // On the quarter hours, whatever was typed.
        let next = minutes > 0 ? (current / 15 + 1) * 15 : (current - 1 + 1440) % 1440 / 15 * 15
        untilMinutes = (next + 1440) % 1440
        untilDraft = Self.clock(untilMinutes)
    }

    private func startUntil() {
        guard let minutes = typedMinutes else {
            untilDraft = Self.clock(untilMinutes)
            return
        }
        controller.start(untilMinutesOfDay: minutes)
        asking = nil
    }

    static func clock(_ minutesOfDay: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(
            year: 2001, month: 1, day: 15, hour: minutesOfDay / 60, minute: minutesOfDay % 60
        )) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}
