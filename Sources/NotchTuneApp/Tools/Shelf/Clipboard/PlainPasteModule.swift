// Ported from Vorssaint (Sources/Vorssaint/Services/QuickTools/PastePlainService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

enum PlainText {
    enum Content: Equatable, Sendable {
        /// Text with formatting to leave behind.
        case formatted(String)
        case plain(String)
        /// A picture or a file, which pastes as usual.
        case asIs
        case empty
    }

    static func content(of board: NSPasteboard) -> Content {
        let types = board.allTypeNames
        guard !types.isEmpty else { return .empty }
        let isFile = types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) || types.contains { $0.contains("promise") }
        guard !isFile else { return .asIs }
        let hasFormatting = types.contains {
            !plainTypes.contains($0) && !$0.hasPrefix("org.nspasteboard.")
        }
        guard hasFormatting else { return board.string(forType: .string).map(Content.plain) ?? .asIs }
        // A copied picture may bring its address along as text.
        if ClipboardReader.hasPictureOnly(types, text: board.string(forType: .string)) { return .asIs }
        if let text = board.string(forType: .string), !text.isEmpty { return .formatted(text) }
        if let data = board.data(forType: .rtf),
           let text = NSAttributedString(rtf: data, documentAttributes: nil)?.string, !text.isEmpty {
            return .formatted(text)
        }
        return .asIs
    }

    private static let plainTypes: Set<String> = [
        "public.utf8-plain-text", "NSStringPboardType", "public.utf16-plain-text", "public.utf16-external-plain-text",
        "com.apple.traditional-mac-plain-text",
    ]
}

/// A shortcut that pastes without formatting, then puts the clipboard back
/// exactly as it was.
@MainActor
@Observable
final class PlainPasteModule: ToolModule {
    /// macOS's own "Paste and Match Style", made to work in every app.
    static let defaultShortcut = ToolShortcut(keyCode: UInt16(kVK_ANSI_V), modifiers: [.option, .shift, .command])

    let id = ToolFeatureID.plainPaste

    var trimsSpaces = false { didSet { if trimsSpaces != oldValue { options.set(trimsSpaces, "trimsSpaces") } } }
    private(set) var shortcut: ToolShortcut?

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let services: ShelfServices
    @ObservationIgnored private let options: ShelfOptions
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var isPasting = false

    init(context: ToolContext, services: ShelfServices) {
        self.context = context
        self.services = services
        options = ShelfOptions(context.defaults, .plainPaste)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        trimsSpaces = options.bool("trimsSpaces", false)
        shortcut = ToolShortcutCenter.saved(id, "paste", default: Self.defaultShortcut, in: context.defaults)
        register()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        services.shortcuts.removeAll(for: id)
        services.paster.restoreBeforeQuitting()
    }

    func setShortcut(_ shortcut: ToolShortcut?) {
        self.shortcut = shortcut
        ToolShortcutCenter.save(shortcut, id, "paste", in: context.defaults)
        register()
    }

    private func register() {
        services.shortcuts.set("\(id.rawValue).paste", shortcut) { [weak self] in
            Task { await self?.paste() }
        }
    }

    func paste() async {
        guard !isPasting else { return }
        isPasting = true
        defer { isPasting = false }
        let target = await services.target()
        switch await services.board.read(PlainText.content) {
        case .empty: break
        case .asIs: await pasteAsUsual(into: target)
        case let .plain(text):
            let trimmed = trimmed(text)
            if trimmed == text { await pasteAsUsual(into: target) } else { await paste(trimmed, into: target) }
        case let .formatted(text): await paste(trimmed(text), into: target)
        }
    }

    private func trimmed(_ text: String) -> String {
        trimsSpaces ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }

    /// A shortcut never brings up a permission question: Settings has the
    /// button for that.
    private func pasteAsUsual(into target: ShelfServices.Target) async {
        guard await services.canPaste() else {
            context.notice("NotchTune isn’t allowed to paste there. Press ⌘V instead.")
            return
        }
        await TransientPaster.waitForModifiers(services.keyboard)
        guard services.isStillIn(target) else { return }
        services.keyboard.press(ShelfKeyboard.keyCode(typing: "v", fallback: kVK_ANSI_V), .maskCommand)
    }

    private func paste(_ text: String, into target: ShelfServices.Target) async {
        guard !text.isEmpty else { return }
        switch await services.paster.paste(text, ifStill: { services.isStillIn(target) }) {
        case .pasted, .interrupted, .leftApp: break
        case .tooLarge: context.notice("There’s too much on the clipboard to set aside.")
        case .notAllowed:
            // The text without its formatting is what was wanted: one ⌘V away.
            await services.board.write(as: .copied) { $0.setString(text, forType: .string) }
            context.notice(ShelfServices.pasteItYourself)
        }
    }

    var settingsView: AnyView? { AnyView(PlainPasteSettings(module: self)) }
}

private struct PlainPasteSettings: View {
    @Bindable var module: PlainPasteModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToolShortcutRow(
                title: "Paste as plain text", subtitle: "Pictures and files paste as usual.",
                name: "plainPaste.paste", shortcut: module.shortcut, onChange: module.setShortcut
            )
            SettingsRowDivider()
            SettingsToggleRow(
                "Trim spaces", subtitle: "Leaves out empty space before and after the text.", isOn: $module.trimsSpaces
            )
        }
    }
}
