import SwiftUI

struct NotesSection: View {
    var module: NotesModule
    var isLive: Bool

    @State private var draft: String
    @State private var isReminder: Bool
    @State private var hasTime: Bool
    @State private var time = Self.nextHour()
    @State private var isExpanded = false
    @State private var showsDone: Bool
    @State private var opened: UUID?

    private static let shortCount = 4

    init(module: NotesModule, isLive: Bool, draft: String = "", isReminder: Bool = false, showsDone: Bool = false, opened: UUID? = nil) {
        self.module = module
        self.isLive = isLive
        _draft = State(initialValue: draft)
        _isReminder = State(initialValue: isReminder)
        _hasTime = State(initialValue: isReminder)
        _showsDone = State(initialValue: showsDone)
        _opened = State(initialValue: opened)
    }

    var body: some View {
        let due = module.due, plain = module.plain, done = module.done
        let shown = ShelfMoreButton.rows(Self.shortCount, of: plain.count)
        ToolCard("Notes", symbol: "note.text") {
            composer
            if module.cannotAlert {
                ShelfNote(text: "Notifications are off, so reminders can’t alert you.", button: "Allow…", action: module.allowAlerts)
            }
            if !module.deleted.isEmpty { undoBar }
            if !due.isEmpty || !plain.isEmpty {
                VStack(spacing: 2) {
                    ForEach(due) { row($0) }
                    ForEach(isExpanded ? plain : Array(plain.prefix(shown))) { row($0) }
                }
                ShelfMoreButton(hidden: plain.count - shown, isExpanded: $isExpanded)
            }
            if !done.isEmpty {
                doneHeader(done)
                if showsDone { VStack(spacing: 2) { ForEach(done) { row($0) } } }
            }
        }
        .task(id: isLive) { if isLive { module.opened() } }
        .onChange(of: isLive) { _, isLive in
            // What's typed stays: closing the notch mustn't lose it.
            guard !isLive else { return }
            isExpanded = false
            showsDone = false
            opened = nil
        }
    }

    // MARK: Writing

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                TextField(
                    "", text: $draft,
                    prompt: Text(isReminder ? "Remind me to…" : "Jot something down").foregroundStyle(V6Palette.paper.opacity(0.38)),
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(V6Palette.paper)
                .lineLimit(1...5)
                .onSubmit(add)
                .accessibilityLabel(isReminder ? "New reminder" : "New note")
                ShelfIconButton(symbol: isReminder ? "bell.fill" : "bell", label: isReminder ? "Make it a note" : "Make it a reminder", isOn: isReminder) {
                    withAnimation(.smooth(duration: 0.18)) { isReminder.toggle() }
                }
                ShelfIconButton(symbol: "arrow.up", label: "Add", isOn: canAdd, action: add)
                    .disabled(!canAdd)
            }
            if isReminder {
                HStack(spacing: 6) {
                    ShelfPillButton(title: hasTime ? "No time" : "Add a time", symbol: hasTime ? "clock.badge.xmark" : "clock") {
                        time = Self.nextHour()
                        withAnimation(.smooth(duration: 0.18)) { hasTime.toggle() }
                    }
                    if hasTime {
                        DatePicker("Remind me at", selection: $time, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                            .labelsHidden()
                            .datePickerStyle(.compact)
                            .colorScheme(.dark)
                            .controlSize(.small)
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(V6Palette.paper.opacity(0.06)))
    }

    private var canAdd: Bool { !draft.allSatisfy { $0.isWhitespace || $0.isNewline } }

    private func add() {
        // A time that passed while it was being typed moves on with the clock.
        let date = isReminder && hasTime ? max(time, Date().addingTimeInterval(1)) : nil
        guard module.add(draft, isReminder: isReminder, at: date) else { return }
        withAnimation(.smooth(duration: 0.2)) {
            draft = ""
            isReminder = false
            hasTime = false
        }
    }

    /// The next full hour, at least half an hour away.
    static func nextHour(after now: Date = Date(), calendar: Calendar = .current) -> Date {
        let soon = now.addingTimeInterval(30 * 60)
        return calendar.dateInterval(of: .hour, for: soon)?.end ?? soon
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ note: Note) -> some View {
        let isOpened = opened == note.id
        let first = ShelfText.firstLine(note.text)
        let isLonger = note.text.count > first.count || first.count > 70
        VStack(alignment: .leading, spacing: 4) {
            ShelfRow(
                title: first, subtitle: isOpened ? nil : subtitle(note, after: first),
                hint: isLonger ? "Shows all of it" : "Copies it"
            ) {
                if isLonger {
                    withAnimation(.smooth(duration: 0.22)) { opened = isOpened ? nil : note.id }
                } else {
                    Task { await module.copy(note) }
                }
            } leading: {
                if note.isReminder { Color.clear.frame(width: 28, height: 28) } else { ShelfTile { ShelfGlyph(symbol: "text.alignleft") } }
            } detail: {
                if module.justCopied == note.id {
                    Label("Copied", systemImage: "checkmark")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(IslandDesignPalette.Status.completed)
                } else if !note.isReminder {
                    ShelfDetailText(ShelfText.age(of: note.createdAt))
                }
            } actions: {
                ShelfIconButton(symbol: "doc.on.doc", label: "Copy") { Task { await module.copy(note) } }
                ShelfIconButton(symbol: "xmark", label: "Delete") {
                    withAnimation(.smooth(duration: 0.2)) { module.delete([note.id]) }
                }
            }
            .opacity(note.isDone ? 0.55 : 1)
            // Over the row, whose own click copies.
            .overlay(alignment: .leading) { if note.isReminder { check(note) } }
            if isOpened {
                Text(note.text)
                    .font(.system(size: 12))
                    .foregroundStyle(ShelfInk.title)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(V6Palette.paper.opacity(0.05)))
                    .transition(.opacity)
            }
        }
    }

    private func check(_ note: Note) -> some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) { module.setDone(note, !note.isDone) }
        } label: {
            Image(systemName: note.isDone ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(note.isDone ? IslandDesignPalette.Status.completed : V6Palette.paper.opacity(0.5))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle(haptic: .confirm))
        .help(note.isDone ? "Not done" : "Done")
        .accessibilityLabel(note.isDone ? "Mark as not done" : "Mark as done")
        .accessibilityValue(ShelfText.firstLine(note.text))
    }

    private func subtitle(_ note: Note, after first: String) -> String? {
        if let date = note.reminderAt {
            return note.isOverdue() ? "Was due \(NoteList.time(date))" : NoteList.time(date)
        }
        let rest = note.text.split(whereSeparator: \.isNewline).dropFirst().map(String.init).joined(separator: "\n")
        return rest.isEmpty ? nil : ShelfText.firstLine(rest)
    }

    private func doneHeader(_ done: [Note]) -> some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(.smooth(duration: 0.2)) { showsDone.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("\(done.count) done")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(showsDone ? 90 : 0))
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ShelfInk.detail)
                .frame(minHeight: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(NotchPlainButtonStyle())
            .accessibilityHint(showsDone ? "Hides them" : "Shows them")
            Spacer(minLength: 8)
            if showsDone {
                ShelfPillButton(title: "Clear done") {
                    withAnimation(.smooth(duration: 0.2)) { module.delete(Set(done.map(\.id))) }
                }
            }
        }
    }

    private var undoBar: some View {
        HStack(spacing: 8) {
            Text(module.deleted.count == 1 ? "Deleted “\(ShelfText.firstLine(module.deleted[0].text, limit: 60))”" : "Deleted \(module.deleted.count) notes")
                .font(.system(size: 11.5))
                .foregroundStyle(V6Palette.paper.opacity(0.6))
                .lineLimit(1)
            Spacer(minLength: 8)
            ShelfPillButton(title: "Undo") { withAnimation(.smooth(duration: 0.2)) { module.undoDelete() } }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(V6Palette.paper.opacity(0.05)))
        .transition(.opacity)
    }
}

struct NotesSettings: View {
    @Bindable var module: NotesModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow("Play a sound with reminders", isOn: $module.playsSound)
            SettingsRowDivider()
            SettingsPickerRow(
                "Clear finished reminders after", selection: $module.days,
                segments: NotesModule.dayChoices.map { .init($0, $0 == 0 ? "Never" : "\($0) days") }
            )
        }
    }
}
