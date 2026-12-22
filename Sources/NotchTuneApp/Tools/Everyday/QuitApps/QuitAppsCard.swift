import SwiftUI

struct QuitAppsCard: View {
    var store: QuitAppsStore
    var isLive: Bool

    var body: some View {
        let apps = store.sorted
        ToolCard("Open Apps", symbol: "macwindow.on.rectangle") {
            HStack(spacing: 6) {
                if store.question == nil {
                    let others = store.targets(keepingFront: true)
                    let all = store.targets(keepingFront: false)
                    if let front = store.frontApp, !others.isEmpty, others.count < all.count {
                        EverydayChip(title: "All but \(front.name)", help: "Quit every app but \(front.name)") {
                            store.ask(.allButFront)
                        }
                        .frame(maxWidth: 220, alignment: .trailing)
                    }
                    if !all.isEmpty {
                        EverydayChip(title: "Quit All", help: "Quit every app you don't keep") { store.ask(.all) }
                    }
                }
            }
            .frame(height: EverydayStyle.controlHeight)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                if let question = store.question {
                    prompt(question).frame(minHeight: EverydayStyle.controlHeight)
                }
                if apps.isEmpty {
                    Text("No apps are open.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(EverydayStyle.paper(0.5))
                } else {
                    // Down the first column, then the second, like Finder.
                    let half = (apps.count + 1) / 2
                    HStack(alignment: .top, spacing: 16) {
                        column(Array(apps.prefix(half)))
                        column(Array(apps.dropFirst(half)))
                    }
                }
            }
        }
        .onChange(of: isLive, initial: true) { _, isLive in
            if isLive { store.appear() } else { store.disappear() }
        }
        .onDisappear { store.disappear() }
    }

    private func column(_ apps: [QuitApp]) -> some View {
        VStack(spacing: 2) {
            ForEach(apps) { QuitAppRow(store: store, app: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func prompt(_ question: QuitAppsStore.Question) -> some View {
        let count = store.targets(keepingFront: question == .allButFront).count
        let title: String, detail: String, action: String
        switch question {
        case .all, .allButFront:
            let front = question == .allButFront ? store.frontApp?.name : nil
            title = count == 1 ? "Quit 1 app?" : "Quit \(count) apps?"
            detail = [front.map { "\($0) stays open." }, "Any with unsaved work ask first."]
                .compactMap { $0 }.joined(separator: " ")
            action = "Quit"
        case let .force(pid):
            title = "Force \(store.apps.first { $0.pid == pid }?.name ?? "this app") to quit?"
            detail = "Anything you haven't saved in it is lost."
            action = "Force Quit"
        }
        return EverydayPrompt(
            symbol: "xmark.app.fill", title: title, detail: detail,
            tint: IslandDesignPalette.Status.waitingForApproval, actionTitle: action, isDestructive: true,
            onDismiss: store.dismissQuestion, onAction: store.answer
        )
    }
}

private struct QuitAppRow: View {
    var store: QuitAppsStore
    let app: QuitApp

    @State private var isHovered = false

    var body: some View {
        let isStuck = store.stuck.contains(app.pid)
        HStack(spacing: 8) {
            Group {
                if let icon = store.icon(app.pid) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "app.fill").resizable().foregroundStyle(EverydayStyle.paper(0.3))
                }
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
            Text(app.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(EverydayStyle.paper(0.9))
                .lineLimit(1)
            if app.pid == store.front {
                tag("Front")
            } else if store.isKept(app) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(EverydayStyle.paper(0.45))
                    .help("Quit All leaves it open")
                    .accessibilityLabel("Kept")
            }
            Spacer(minLength: 4)
            if isStuck {
                EverydayChip(title: "Force Quit…", look: .destructive, help: "\(app.name) is still open. Force it to quit") {
                    store.ask(.force(app.pid))
                }
            } else {
                if let bytes = store.memory[app.pid] {
                    Text(TopProcessesMath.memoryText(Double(bytes)))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(EverydayStyle.paper(0.5))
                }
                if store.quitting.contains(app.pid) {
                    ProgressView().controlSize(.small).frame(width: 22, height: 22)
                } else {
                    EverydayIconButton(symbol: "xmark", help: "Quit \(app.name)", size: 22) { store.quit(app.pid) }
                }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 3)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(EverydayStyle.paper(isHovered ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Quit") { store.quit(app.pid) }
            Button("Force Quit…") { store.ask(.force(app.pid)) }
            if let id = app.bundleID, !store.isAlwaysKept(app) {
                Divider()
                Button(store.isKept(app) ? "Let Quit All Quit It" : "Keep Open in Quit All") {
                    store.setKept(!store.isKept(app), id)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(EverydayStyle.paper(0.6))
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(Capsule().fill(EverydayStyle.paper(0.1)))
    }
}
