import AppKit
import NotchTuneCore
import SwiftUI

/// Drafts belong to the session, even if a notification replaces its view.
@MainActor @Observable
final class SessionChatState {
    var selectedID: String?
    var drafts: [String: String] = [:]
    private(set) var sending: Set<String> = []
    private(set) var failed: Set<String> = []

    func send(to session: AgentSession, using sender: @escaping @Sendable (String, AgentSession) -> Bool) {
        let id = session.id
        guard TerminalTextSender.canChat(to: session, enabled: true),
              let text = drafts[id], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              sending.insert(id).inserted else { return }
        failed.remove(id)
        Task {
            let success = await Task.detached(priority: .userInitiated) { sender(text, session) }.value
            sending.remove(id)
            if success {
                if drafts[id] == text { drafts[id] = nil }
            } else {
                failed.insert(id)
            }
        }
    }
}

struct ConversationTurnView: View {
    let turn: ConversationTurn
    let agent: String

    /// Agents write Markdown: bold, code and links are drawn, and the lines
    /// stay as they are. The user's own words are shown as typed.
    private var text: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard !turn.fromUser, let drawn = try? AttributedString(markdown: turn.text, options: options) else {
            return AttributedString(turn.text)
        }
        return drawn
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(turn.fromUser ? "You" : agent)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(turn.fromUser ? Color.accentColor : V6Palette.paper.opacity(0.65))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

struct SessionChatView: View {
    let model: AppModel
    let session: AgentSession
    @State private var turns: [ConversationTurn] = []
    @State private var copied = false
    private var chat: SessionChatState { model.chat }
    private var draft: String { chat.drafts[session.id] ?? "" }
    private var sending: Bool { chat.sending.contains(session.id) }
    private var canSend: Bool { TerminalTextSender.canChat(to: session, enabled: true) }
    private var isEmptyDraft: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var canOpen: Bool {
        guard let name = session.jumpTarget?.terminalApp else { return false }
        return !name.isEmpty && name.lowercased() != "unknown"
    }

    var body: some View {
        VStack(spacing: 9) {
            HStack {
                Button { chat.selectedID = nil } label: {
                    Image(systemName: "chevron.left").frame(width: 24, height: 24)
                }
                .accessibilityLabel("Back to sessions")
                Text(session.spotlightWorkspaceName).fontWeight(.semibold).lineLimit(1)
                Spacer()
                Text(session.phase.displayName).foregroundStyle(.secondary)
                if canOpen {
                    Button("Open") { model.jumpToSession(session) }
                }
            }
            history
            if session.phase.requiresAttention {
                Button("Review request in Agents") { chat.selectedID = nil }
            } else {
                composer
            }
        }
        .buttonStyle(NotchPlainButtonStyle())
        .font(.system(size: 12))
        .foregroundStyle(V6Palette.paper)
        .padding(.top, 8)
        .onChange(of: draft, initial: true) { _, value in
            copied = false
            model.overlay.hasChatDraft = !value.isEmpty
        }
        .onDisappear { model.overlay.hasChatDraft = false }
        .task(id: session.updatedAt) {
            let snapshot = session
            let result = await Task.detached(priority: .utility) { ConversationTurn.recent(for: snapshot) }.value
            guard !Task.isCancelled else { return }
            if result != turns { turns = result }
        }
    }

    private var history: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if turns.isEmpty {
                        Text("No recent messages available").foregroundStyle(.secondary)
                    }
                    ForEach(turns.indices, id: \.self) { index in
                        ConversationTurnView(turn: turns[index], agent: session.tool.displayName)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .frame(height: 155)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            .onChange(of: turns, initial: true) { _, _ in reader.scrollTo("end", anchor: .bottom) }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Message \(session.tool.displayName)", text: Binding(
                    get: { draft },
                    set: { chat.drafts[session.id] = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.plain)
                .disabled(sending)
                .onSubmit { if canSend { send() } }
                if !canSend || chat.failed.contains(session.id) {
                    Button(canOpen ? "Copy & Open" : "Copy") {
                        let board = NSPasteboard.general
                        board.clearContents()
                        copied = board.setString(draft, forType: .string)
                        if copied && canOpen { model.jumpToSession(session) }
                    }
                    .disabled(sending || draft.isEmpty)
                }
                if canSend {
                    // As in Messages.
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 22, weight: .medium))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, isEmptyDraft ? Color.white.opacity(0.18) : Color(red: 0.04, green: 0.52, blue: 1))
                            .opacity(sending ? 0.5 : 1)
                    }
                    .disabled(sending || isEmptyDraft)
                    .help("Send")
                    .accessibilityLabel(sending ? "Sending" : "Send")
                }
            }
            .padding(.leading, 13)
            .padding(.trailing, canSend ? 5 : 13)
            .frame(minHeight: 32)
            .background(.white.opacity(0.09), in: Capsule())
            if copied {
                Text("Copied. Paste into the agent prompt.")
            } else if chat.failed.contains(session.id) {
                Text("Not sent. The agent may be asking something, or its prompt has a draft.")
            } else if !canSend {
                Text("Paste the message into the agent prompt to send it.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func send() {
        guard let live = model.surfacedSessions.first(where: { $0.id == session.id }),
              live.jumpTarget == session.jumpTarget, live.tool == session.tool else { return }
        chat.send(to: live, using: model.replySender)
    }
}
