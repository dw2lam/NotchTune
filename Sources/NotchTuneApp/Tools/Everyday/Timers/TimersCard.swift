import SwiftUI

/// Timers in the Tools tab: the setter while nothing runs, then a row per
/// timer with the setter behind "New".
struct TimersCard: View {
    var store: TimersStore
    var isLive: Bool

    @State private var isAdding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsSetter: Bool { store.items.isEmpty || isAdding }

    var body: some View {
        @Bindable var options = store.options
        ToolCard("Timers", symbol: "timer") {
            HStack(spacing: 6) {
                if showsSetter {
                    EverydayModePicker(
                        label: "Kind of timer",
                        modes: [(.timer, "Timer"), (.focus, "Focus"), (.stopwatch, "Stopwatch")],
                        selection: $options.lastKind
                    )
                }
                if !store.items.isEmpty {
                    EverydayIconButton(
                        symbol: isAdding ? "xmark" : "plus", help: isAdding ? "Close" : "New timer", size: 20
                    ) { isAdding.toggle() }
                        .disabled(!isAdding && !store.canAdd)
                }
            }
            .frame(height: 20)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(store.items) { item in
                    TimerRow(store: store, item: item, isLive: isLive)
                }
                if showsSetter {
                    if !store.items.isEmpty {
                        Rectangle().fill(EverydayStyle.paper(0.08)).frame(height: 0.5)
                    }
                    TimerSetter(store: store) { isAdding = false }
                        .disabled(!store.canAdd)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: store.items.map(\.id))
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: isAdding)
    }
}

// MARK: - Setter

/// Two rows whatever the kind, so switching between them moves nothing.
struct TimerSetter: View {
    var store: TimersStore
    var onStart: () -> Void

    @State private var label = ""
    @State private var typed = ""

    private var options: TimerOptions { store.options }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                switch options.lastKind {
                case .timer: timerFields
                case .focus: focusFields
                case .stopwatch: stopwatchFields
                }
                EverydayIconButton(symbol: "play.fill", help: startHelp, size: 34, isProminent: true) { start() }
            }
            .frame(height: TimerRuler.height)
            HStack(spacing: 6) {
                switch options.lastKind {
                case .timer: presets
                case .focus: caption(focusSummary)
                case .stopwatch: caption("Counts up until you stop it.")
                }
            }
            .frame(height: EverydayStyle.controlHeight)
        }
    }

    // MARK: Timer

    @ViewBuilder
    private var timerFields: some View {
        TimerRuler(minutes: Binding(
            get: { TimerRulerScale.minute(Double(options.lastSeconds) / 60) },
            set: { options.lastSeconds = $0 * 60 }
        ), label: "Timer length")
        TimerDurationField(seconds: Binding(
            get: { options.lastSeconds }, set: { options.lastSeconds = $0 }
        ), draft: $typed) { start() }
            .frame(width: 100)
    }

    @ViewBuilder
    private var presets: some View {
        ForEach(options.presets, id: \.self) { seconds in
            EverydayChip(title: TimerText.short(seconds), help: "Start a \(TimerText.spoken(seconds)) timer") {
                begin(seconds)
            }
        }
        Spacer(minLength: 8)
        TextField("Name", text: $label, prompt: Text("Add a name").foregroundStyle(EverydayStyle.paper(0.38)))
            .textFieldStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(EverydayStyle.paper(0.9))
            .onSubmit { start() }
            .padding(.horizontal, 10)
            .frame(width: 132, height: EverydayStyle.controlHeight)
            .background(Capsule().fill(EverydayStyle.paper(0.04)))
            .overlay(Capsule().strokeBorder(EverydayStyle.paper(0.08), lineWidth: 0.5).allowsHitTesting(false))
            .accessibilityLabel("Timer name, optional")
    }

    // MARK: Focus

    @ViewBuilder
    private var focusFields: some View {
        let plan = Binding(get: { options.plan }, set: { options.plan = $0.clamped })
        TimerStepper(title: "Focus", value: plan.focusMinutes, step: 5, range: FocusPlan.focusRange, unit: "min")
        TimerStepper(title: "Break", value: plan.shortBreakMinutes, step: 1, range: FocusPlan.breakRange, unit: "min")
        TimerStepper(title: "Long break", value: plan.longBreakMinutes, step: 5, range: FocusPlan.breakRange, unit: "min")
        TimerStepper(title: "Rounds", value: plan.rounds, step: 1, range: FocusPlan.roundRange, unit: "")
    }

    private var focusSummary: String {
        let end = store.now.addingTimeInterval(Double(options.plan.totalMinutes) * 60)
        return "Done around \(end.formatted(date: .omitted, time: .shortened)), breaks included."
    }

    // MARK: Stopwatch

    @ViewBuilder
    private var stopwatchFields: some View {
        Text("0:00")
            .font(.system(size: 26, weight: .light))
            .monospacedDigit()
            .foregroundStyle(EverydayStyle.paper(0.9))
        Spacer(minLength: 0)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(EverydayStyle.paper(0.5))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Starting

    private var startHelp: String {
        switch options.lastKind {
        case .timer: "Start a \(TimerText.spoken(Self.length(typed: typed, last: options.lastSeconds))) timer"
        case .focus: "Start focusing"
        case .stopwatch: "Start the stopwatch"
        }
    }

    private func start() {
        switch options.lastKind {
        case .timer: return begin(Self.length(typed: typed, last: options.lastSeconds))
        case .focus: store.startFocus()
        case .stopwatch: store.startStopwatch()
        }
        onStart()
    }

    /// What's typed counts even before Return: clicking Play doesn't take the
    /// keyboard from the field.
    nonisolated static func length(typed: String, last: Int) -> Int {
        TimerDurationParser.seconds(from: typed).map { Int($0) } ?? last
    }

    private func begin(_ seconds: Int) {
        options.lastSeconds = seconds
        store.startCountdown(TimeInterval(seconds), label: label)
        label = ""
        onStart()
    }
}

/// The chosen length, large, and a place to type one: "7:30", "90s", "1h30".
struct TimerDurationField: View {
    @Binding var seconds: Int
    @Binding var draft: String
    var onStart: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(size: 24, weight: .light))
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .minimumScaleFactor(0.6)
            .foregroundStyle(EverydayStyle.paper(isValid ? 0.95 : 0.5))
            .focused($isFocused)
            .onSubmit {
                guard commit() else { return }
                onStart()
            }
            .onChange(of: isFocused) { _, focused in if !focused { _ = commit() } }
            .onChange(of: seconds, initial: true) { _, _ in draft = text }
            .help("Type a time, like 7:30, 90s or 1h30")
            .accessibilityLabel("Timer length")
            .accessibilityValue(TimerText.spoken(seconds))
    }

    private var text: String { TimerText.countdown(TimeInterval(seconds)) }
    private var isValid: Bool { TimerDurationParser.seconds(from: draft) != nil }

    /// Keeps what was typed, or puts the last good time back.
    private func commit() -> Bool {
        guard let typed = TimerDurationParser.seconds(from: draft) else {
            draft = text
            return false
        }
        seconds = Int(typed)
        draft = text
        return true
    }
}

/// A small number with − and +.
private struct TimerStepper: View {
    let title: String
    @Binding var value: Int
    let step: Int
    let range: ClosedRange<Int>
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(EverydayStyle.paper(0.5))
            HStack(spacing: 6) {
                EverydayIconButton(symbol: "minus", help: "Less", size: 18) { change(-step) }
                    .disabled(value <= range.lowerBound)
                Text(unit.isEmpty ? "\(value)" : "\(value) \(unit)")
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(EverydayStyle.paper(0.95))
                    .frame(minWidth: unit.isEmpty ? 16 : 46)
                EverydayIconButton(symbol: "plus", help: "More", size: 18) { change(step) }
                    .disabled(value >= range.upperBound)
            }
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(unit.isEmpty ? "\(value)" : "\(value) minutes")
        .accessibilityAdjustableAction { change($0 == .increment ? step : -step) }
    }

    /// Lands on multiples of the step: 25, 20, … 5, 1.
    private func change(_ delta: Int) {
        let next = delta > 0 ? (value / step + 1) * step : (value - 1) / step * step
        value = min(range.upperBound, max(range.lowerBound, next))
    }
}

// MARK: - Rows

struct TimerRow: View {
    var store: TimersStore
    let item: TimerItem
    var isLive: Bool

    var body: some View {
        HStack(spacing: 10) {
            if item.isRunning, isLive {
                TimelineView(.periodic(from: TimerText.tickStart(item, now: store.now), by: 1)) { _ in
                    face(store.now)
                }
            } else {
                face(store.now)
            }
            actions
        }
        .frame(height: 34)
        .accessibilityElement(children: .contain)
    }

    private func face(_ now: Date) -> some View {
        HStack(spacing: 10) {
            ring(now)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(EverydayStyle.paper(0.92))
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(EverydayStyle.paper(0.5))
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if !item.isFinished {
                Text(TimerText.reading(item, at: now))
                    .font(.system(size: 24, weight: .light))
                    .monospacedDigit()
                    .foregroundStyle(item.isPaused ? EverydayStyle.paper(0.5) : EverydayStyle.paper(0.95))
                    .accessibilityLabel(item.countsUp ? "Elapsed" : "Time left")
                    .accessibilityValue(TimerText.spoken(Int(item.reading(at: now))))
            }
        }
    }

    /// Pause and resume, inside how much is gone.
    private func ring(_ now: Date) -> some View {
        Button { item.isFinished ? store.stopRinging() : store.togglePause(item.id) } label: {
            ZStack {
                Circle().stroke(EverydayStyle.paper(0.12), lineWidth: 2.5)
                if !item.countsUp {
                    Circle()
                        .trim(from: 0, to: item.isFinished ? 1 : 1 - item.progress(at: now))
                        .stroke(EverydayStyle.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .opacity(item.isPaused ? 0.5 : 1)
                }
                Image(systemName: item.isFinished ? "bell.fill" : item.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(item.isFinished ? EverydayStyle.accent : EverydayStyle.paper(0.85))
            }
            .padding(1.25)
            .frame(width: 28, height: 28)
            .contentShape(Circle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .help(item.isFinished ? "Silence" : item.isPaused ? "Resume" : "Pause")
        .accessibilityLabel(item.isFinished ? "Silence \(title)" : item.isPaused ? "Resume \(title)" : "Pause \(title)")
    }

    private var title: String {
        if item.isFinished { return item.isSessionDone ? "Session done" : TimersStore.doneTitle(item) }
        switch item.kind {
        case .timer: return item.label.isEmpty ? "\(TimerText.short(Int(item.duration.rounded()))) timer" : item.label
        case .focus: return item.phase.title
        case .stopwatch: return "Stopwatch"
        }
    }

    private var detail: String? {
        if let finished = item.finishedAt {
            if item.kind == .focus { return TimersStore.doneDetail(item, startsNext: false) }
            return "Ended at \(finished.formatted(date: .omitted, time: .shortened))"
        }
        let round = item.plan.map { "Round \(max(1, item.round)) of \($0.rounds)" }
        let when = item.isPaused ? "Paused"
            : item.endsAt.map { "Ends at \($0.formatted(date: .omitted, time: .shortened))" }
        return [round, when].compactMap { $0 }.joined(separator: " · ").nonEmpty
    }

    private var actions: some View {
        HStack(spacing: 6) {
            if item.canStartNext {
                EverydayChip(title: item.nextPhase == .focus ? "Focus" : "Start break", symbol: "play.fill", look: .prominent) {
                    store.startNext(item.id)
                }
            } else if item.isFinished, item.kind == .timer {
                EverydayChip(title: "Repeat", symbol: "arrow.counterclockwise") { store.restart(item.id) }
            }
            if !item.countsUp, !item.isSessionDone {
                EverydayChip(title: "+1m", help: "Add a minute to \(title)") { store.add(60, to: item.id) }
            }
            if item.isFinished {
                EverydayChip(title: "Done", look: item.canStartNext ? .plain : .prominent, help: "Dismiss \(title)") {
                    store.remove(item.id)
                }
            } else {
                EverydayIconButton(symbol: "xmark", help: "Cancel \(title)") { store.remove(item.id) }
            }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
