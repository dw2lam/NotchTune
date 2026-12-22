// Ported from Vorssaint (Sources/Vorssaint/Services/URLCleanerService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation
import SwiftUI

/// Cleans a copied link on its own, or when a shortcut asks.
@MainActor
@Observable
final class CleanLinksModule: ToolModule {
    let id = ToolFeatureID.cleanURL

    var isAutomatic = true {
        didSet {
            guard isAutomatic != oldValue else { return }
            options.set(isAutomatic, "automatic")
            listen()
        }
    }
    var rules = LinkCleaning.Rules() {
        didSet {
            guard rules != oldValue else { return }
            options.set(LinkCleaning.stored(rules.added), "addedNames")
            options.set(LinkCleaning.stored(rules.disabled), "disabledNames")
        }
    }
    private(set) var shortcut: ToolShortcut?
    /// The last link cleaned, for Settings. Kept in memory only.
    private(set) var lastRemoved: [String] = []

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let services: ShelfServices
    @ObservationIgnored private let options: ShelfOptions
    @ObservationIgnored private var isRunning = false

    init(context: ToolContext, services: ShelfServices) {
        self.context = context
        self.services = services
        options = ShelfOptions(context.defaults, .cleanURL)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        isAutomatic = options.bool("automatic", true)
        rules = LinkCleaning.Rules(added: options.string("addedNames"), disabled: options.string("disabledNames"))
        shortcut = ToolShortcutCenter.saved(id, "clean", in: context.defaults)
        registerShortcut()
        listen()
    }

    /// With only the shortcut there's nothing to watch the clipboard for.
    private func listen() {
        guard isRunning, isAutomatic else { return services.watcher.stopListening(id) }
        services.watcher.listen(id, order: .clean) { [weak self] change in
            await self?.cleanAutomatically(change) ?? change
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        services.watcher.stopListening(id)
        services.shortcuts.removeAll(for: id)
        lastRemoved = []
    }

    func setShortcut(_ shortcut: ToolShortcut?) {
        self.shortcut = shortcut
        ToolShortcutCenter.save(shortcut, id, "clean", in: context.defaults)
        registerShortcut()
    }

    private func registerShortcut() {
        services.shortcuts.set("\(id.rawValue).clean", shortcut) { [weak self] in
            Task { await self?.cleanNow() }
        }
    }

    var settingsView: AnyView? { AnyView(CleanLinksSettings(module: self)) }

    // MARK: Cleaning

    private func cleanAutomatically(_ change: PasteboardChange) async -> PasteboardChange {
        guard isAutomatic, change.ownWrite == nil, LinkCleaning.canRewrite(types: change.types), !services.board.isBlocked
        else { return change }
        guard case let .cleaned(count, removed) = await rewrite(ifStill: change.changeCount) else { return change }
        lastRemoved = removed
        // The cleaned link is the user's copy now: the history records it,
        // and only it.
        return PasteboardChange(
            changeCount: count, types: change.types, sources: change.sources, source: change.source, ownWrite: nil
        )
    }

    func cleanNow() async {
        switch await rewrite(ifStill: nil) {
        case let .cleaned(_, removed):
            lastRemoved = removed
            context.notice("Link cleaned: \(removed.count) tracking parameter\(removed.count == 1 ? "" : "s") removed.")
        case .nothingToRemove: context.notice("That link is already clean.")
        case .notALink: context.notice("Copy a link first.")
        }
    }

    private enum Rewrite: Sendable {
        case cleaned(count: Int, removed: [String])
        case nothingToRemove, notALink
    }

    private struct Copy: Sendable {
        var changeCount: Int
        var link: String
        var result: LinkCleaning.Result
        var html: String?
        var name: String?
        var marks: [String: Data]
    }

    private func rewrite(ifStill expected: Int?) async -> Rewrite {
        let rules = rules
        let copy: Copy? = await services.board.read { board in
            let count = board.changeCount
            if let expected, expected != count { return nil }
            guard (board.pasteboardItems?.count ?? 0) == 1, LinkCleaning.canRewrite(types: board.allTypeNames),
                  let text = board.string(forType: .string), text.utf16.count <= 16_384,
                  let result = LinkCleaning.clean(text, rules: rules)
            else { return nil }
            let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // A copy whose rich text says more than the link is left alone.
            var html: String?
            if !result.removed.isEmpty, let original = board.string(forType: .html) {
                guard let swapped = LinkCleaning.replacing(link, with: result.url, inHTML: original) else { return nil }
                html = swapped
            }
            var marks: [String: Data] = [:]
            for mark in [PasteboardMark.source, PasteboardMark.remote] {
                marks[mark] = board.data(forType: .init(mark))
            }
            return Copy(
                changeCount: count, link: link, result: result, html: html,
                name: board.string(forType: .init("public.url-name")), marks: marks
            )
        }
        guard let copy else { return .notALink }
        guard !copy.result.removed.isEmpty else { return .nothingToRemove }
        let count = await services.board.write(as: .copied, ifStill: copy.changeCount) { board in
            let item = NSPasteboardItem()
            item.setString(copy.result.url, forType: .string)
            item.setString(copy.result.url, forType: .URL)
            if let html = copy.html { item.setString(html, forType: .html) }
            if let name = copy.name { item.setString(name, forType: .init("public.url-name")) }
            for (mark, data) in copy.marks { item.setData(data, forType: .init(mark)) }
            board.writeObjects([item])
        }
        guard let count else { return .notALink }
        return .cleaned(count: count, removed: copy.result.removed)
    }
}

private struct CleanLinksSettings: View {
    @Bindable var module: CleanLinksModule
    @State private var site = LinkCleaning.allSites
    @State private var draft = ""
    @State private var siteDraft = ""
    @State private var trial = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow(
                "Clean links when copied", subtitle: "Off: only the shortcut cleans them.", isOn: $module.isAutomatic
            )
            SettingsRowDivider()
            ToolShortcutRow(
                title: "Clean the copied link", name: "cleanURL.clean", shortcut: module.shortcut,
                onChange: module.setShortcut
            )
            SettingsRowDivider()
            SettingsStackedRow("Try a link", subtitle: "See what would be removed.") {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("https://", text: $trial)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Link to try")
                    if !trial.isEmpty { trialResult }
                }
            }
            SettingsRowDivider()
            SettingsStackedRow("Removed parameters", subtitle: "Click one to keep it in links.") { ruleEditor }
        }
    }

    @ViewBuilder private var trialResult: some View {
        if let result = LinkCleaning.clean(trial, rules: module.rules) {
            Text(result.url)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(3)
            Text(result.removed.isEmpty ? "Nothing to remove." : "Removes \(result.removed.joined(separator: ", ")).")
                .font(SettingsMetrics.rowSubtitleFont)
                .foregroundStyle(.secondary)
        } else {
            Text("That isn’t a web link.")
                .font(SettingsMetrics.rowSubtitleFont)
                .foregroundStyle(.secondary)
        }
    }

    private var ruleEditor: some View {
        let groups = LinkCleaning.groups(module.rules)
        let group = groups.first { $0.site == site } ?? groups[0]
        return VStack(alignment: .leading, spacing: 10) {
            Picker("Site", selection: $site) {
                Text("Every site").tag(LinkCleaning.allSites)
                Divider()
                ForEach(groups.dropFirst()) { Text($0.site).tag($0.site) }
            }
            .fixedSize()
            ShelfFlowLayout(spacing: 6) {
                ForEach(group.names) { name in
                    RuleChip(name: name) {
                        module.rules.setEnabled(name.name, on: group.site, !name.isEnabled)
                    } remove: {
                        module.rules.remove(name.name, from: group.site)
                    }
                }
            }
            HStack(spacing: 6) {
                TextField("Parameter", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130)
                    .onSubmit(add)
                TextField("Site (all if empty)", text: $siteDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(LinkCleaning.parameterName(from: draft) == nil
                        || (!siteDraft.isEmpty && LinkCleaning.siteKey(from: siteDraft) == nil))
            }
        }
    }

    private func add() {
        guard let name = LinkCleaning.parameterName(from: draft) else { return }
        var target = LinkCleaning.allSites
        if !siteDraft.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let key = LinkCleaning.siteKey(from: siteDraft) else { return }
            target = key
        }
        module.rules.add(name, to: target)
        site = target
        draft = ""
        siteDraft = ""
    }
}

private struct RuleChip: View {
    let name: LinkCleaning.Group.Name
    let toggle: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                Text(name.name == LinkCleaning.anyUTM ? "utm_…" : name.name)
                    .strikethrough(!name.isEnabled)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name.name)
            .accessibilityValue(name.isEnabled ? "Removed" : "Kept")
            if !name.isBuiltIn {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete \(name.name)")
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(SettingsTheme.paper.opacity(name.isEnabled ? 0.9 : 0.4))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(SettingsTheme.paper.opacity(name.isEnabled ? 0.1 : 0.04)))
    }
}
