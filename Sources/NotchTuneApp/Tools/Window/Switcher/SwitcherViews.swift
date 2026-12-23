// Ported from Vorssaint (UI/Switcher/SwitcherView.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

@MainActor
final class SwitcherPanel: SwitcherPresenting {
    private var panel: WindowPanel?

    func show(_ model: SwitcherModel, frame: CGRect, actions: SwitcherActions) {
        let panel = panel ?? WindowPanel(level: .popUpMenu)
        if self.panel == nil {
            self.panel = panel
            panel.acceptsMouseMovedEvents = true
            panel.setView(SwitcherView(model: model, actions: actions))
        }
        panel.place(frame)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        var words = AttributedString(text)
        words.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(words).post()
    }
}

struct SwitcherView: View {
    let model: SwitcherModel
    var actions = SwitcherActions()

    var body: some View {
        VStack(spacing: 0) {
            SwitcherBar(session: model.session, hasKeys: model.hasKeys)
                .frame(height: SwitcherLayout.bar, alignment: .top)
            if model.session.items.isEmpty {
                Text("Nothing matches")
                    .font(.system(size: 12.5))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.layout.scrolls {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) { list }
                        .onChange(of: model.session.selected, initial: true) { _, id in
                            if let id { proxy.scrollTo(id) }
                        }
                }
            } else {
                list.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(SwitcherLayout.padding)
        .frame(width: model.layout.size.width, height: model.layout.size.height)
        .background(WindowPanelSurface(radius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App Switcher")
    }

    @ViewBuilder private var list: some View {
        let session = model.session
        if model.layout.look == .list {
            LazyVStack(spacing: 2) {
                ForEach(session.items) { window in
                    SwitcherRow(window: window, isSelected: window.id == session.selected, actions: actions).id(window.id)
                }
            }
        } else {
            let width = SwitcherLayout.cardWidth(model.layout.picture)
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(width), spacing: SwitcherLayout.spacing), count: model.layout.columns),
                spacing: SwitcherLayout.spacing
            ) {
                ForEach(session.items) { window in
                    SwitcherCard(
                        window: window, image: window.windowID.flatMap { model.thumbnails?.images[$0] },
                        width: model.layout.picture, isSelected: window.id == session.selected, actions: actions
                    ).id(window.id)
                }
            }
        }
    }
}

/// What's typed, or how to start; the other keys on the right.
private struct SwitcherBar: View {
    let session: SwitcherSession
    let hasKeys: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(session.isSearching ? 0.75 : 0.35))
                .accessibilityHidden(true)
            if session.isSearching {
                HStack(spacing: 1) {
                    Text(session.query)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(V6Palette.paper)
                        .lineLimit(1)
                        .truncationMode(.head)
                    RoundedRectangle(cornerRadius: 1).fill(V6Palette.paper.opacity(0.7)).frame(width: 1.5, height: 14)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Search")
                .accessibilityValue(session.query)
            } else {
                Text("Space to search")
                    .font(.system(size: 11.5))
                    .foregroundStyle(V6Palette.paper.opacity(0.4))
            }
            Spacer(minLength: 12)
            if hasKeys, !session.isSearching {
                HStack(spacing: 11) {
                    hint("W", "close")
                    hint("Q", "quit")
                    hint("M", "minimize")
                    hint("H", "hide")
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 20)
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 11, weight: .semibold)).foregroundStyle(V6Palette.paper.opacity(0.55))
            Text(text).font(.system(size: 11)).foregroundStyle(V6Palette.paper.opacity(0.35))
        }
        .fixedSize()
    }
}

private struct SwitcherCard: View {
    let window: AppWindow
    let image: CGImage?
    let width: CGFloat
    let isSelected: Bool
    let actions: SwitcherActions

    var body: some View {
        VStack(spacing: 6) {
            WindowPicture(window: window, image: image, width: width)
            HStack(spacing: 6) {
                if image != nil {
                    Image(nsImage: AppIcons.icon(window.app)).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                }
                Text(window.name)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(V6Palette.paper.opacity(isSelected ? 1 : 0.7))
                    .lineLimit(1)
                    .truncationMode(.tail)
                WindowStateBadges(window: window)
            }
            .frame(width: width - 8, height: SwitcherLayout.caption - 6)
        }
        .padding(SwitcherLayout.cardPadding)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(V6Palette.paper.opacity(isSelected ? 0.17 : 0))
        }
        .switcherEntry(window, isSelected: isSelected, actions: actions)
    }
}

private struct SwitcherRow: View {
    let window: AppWindow
    let isSelected: Bool
    let actions: SwitcherActions

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: AppIcons.icon(window.app)).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
                .opacity(window.isMinimized || window.isHidden ? 0.6 : 1)
            Text(window.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(isSelected ? 1 : 0.85))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            WindowStateBadges(window: window)
            if window.name != window.app.name {
                Text(window.app.name)
                    .font(.system(size: 11.5))
                    .foregroundStyle(V6Palette.paper.opacity(0.45))
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: SwitcherLayout.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(V6Palette.paper.opacity(isSelected ? 0.17 : 0))
        }
        .switcherEntry(window, isSelected: isSelected, actions: actions)
    }
}

private extension View {
    func switcherEntry(_ window: AppWindow, isSelected: Bool, actions: SwitcherActions) -> some View {
        contentShape(Rectangle())
            .onContinuousHover { if case .active = $0 { actions.point(window) } }
            .onTapGesture { actions.choose(window) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(window.spokenLabel)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { actions.choose(window) }
            .accessibilityAction(named: "Close") { actions.close(window) }
    }
}

// MARK: - Settings

struct AppSwitcherSettings: View {
    var module: AppSwitcherModule
    @Bindable var options: OptionBox<SwitcherOptions>
    var canTakeCommandTab = true
    var canCapture = false
    var canStepDesktop = true

    private static let places = [
        SettingsSegment(SwitcherPlace.inOrder, "In order"), SettingsSegment(.last, "At the end"), SettingsSegment(.hide, "Leave out"),
    ]

    var body: some View {
        shortcut("Switch windows", "Hold the keys, press again to go on, let go to switch. Add ⇧ to go back.", AppSwitcherModule.everything)
        shortcut("Only the front app's windows", nil, AppSwitcherModule.frontApp)
        if canTakeCommandTab {
            SettingsToggleRow(
                "Use ⌘Tab too", subtitle: "Replaces the macOS app switcher while this is on.", isOn: $options.value.takesCommandTab
            )
        }
        SettingsToggleRow("Stay open after letting go", subtitle: "Then pick with Return or a click.", isOn: $options.value.staysOpen)
        SettingsRowDivider()
        SettingsPickerRow("Show windows as", subtitle: pictureNote, selection: $options.value.look, style: .segmented, segments: [
            SettingsSegment(.pictures, "Pictures"), SettingsSegment(.list, "List"),
        ])
        if options.value.look == .pictures {
            SettingsPickerRow("Size", selection: $options.value.size, style: .segmented, segments: PreviewSize.segments)
        }
        SettingsPickerRow("One entry for", selection: $options.value.entries, style: .segmented, segments: [
            SettingsSegment(.windows, "Each window"), SettingsSegment(.apps, "Each app"),
        ])
        SettingsRowDivider()
        SettingsPickerRow("Minimized windows", selection: $options.value.minimized, segments: Self.places)
        SettingsPickerRow("Hidden apps", selection: $options.value.hidden, segments: Self.places)
        SettingsToggleRow(
            "Apps with no open window", subtitle: "Picking one opens a window again.", isOn: $options.value.showsEmptyApps
        )
        SettingsToggleRow(
            "Reopen on the last desktop",
            subtitle: canStepDesktop
                ? "Minimized and closed windows open on the desktop they were on, not on this one."
                : "Needs “Move left a space” and “Move right a space” in macOS Keyboard Shortcuts.",
            isOn: $options.value.returnsToDesktop
        )
        SettingsToggleRow("Only windows on this desktop", isOn: $options.value.onlyThisSpace)
        SettingsToggleRow("Only windows on the pointer's display", isOn: $options.value.onlyThisDisplay)
        WindowAppListRow(title: "Leave out", subtitle: "Apps that never show in the switcher.", apps: $options.value.excluded)
        SettingsRowDivider()
        SettingsToggleRow(
            "Keys for the selected window", subtitle: "W closes it, M minimizes it, H hides its app and Q quits its app.",
            isOn: $options.value.hasKeys
        )
        SettingsToggleRow("Select with the pointer", isOn: $options.value.followsPointer)
    }

    private var pictureNote: String? {
        options.value.look == .pictures && !canCapture ? "App icons until \(PermissionKind.screenRecording.title) is allowed." : nil
    }

    private func shortcut(_ title: String, _ subtitle: String?, _ name: String) -> some View {
        ToolShortcutRow(title: title, subtitle: subtitle, name: "appSwitcher.\(name)", shortcut: module.shortcuts[name]) {
            module.setShortcut($0, for: name)
        }
    }
}
