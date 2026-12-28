import AppKit
import Combine
import os
import QuartzCore
import SwiftUI
import NotchTuneCore

@MainActor
final class OverlayPanelController {
    private struct FileDragPresentationSnapshot {
        let notchStatus: NotchStatus
        let openReason: NotchOpenReason?
        let surface: IslandSurface
        let activeTab: IslandTab
    }

    // Opened-panel widths only — the closed pill is unaffected. Wide enough for
    // multiple agent usage chips in the header: on notched displays the lanes
    // flanking the physical notch get the extra room; external/top-bar displays
    // get one continuous row.
    nonisolated static let preferredNotchOpenedPanelWidth: CGFloat = 620
    private static let preferredTopBarOpenedPanelWidth: CGFloat = 640
    private static let preferredNotificationPanelWidth: CGFloat = NotificationSurfaceMetrics.panelWidth
    private static let openedContentWidthPadding: CGFloat = 0
    private static let openedContentBottomPadding: CGFloat = 0
    private static let openedRowSpacing: CGFloat = 0
    // Content padding top + scroll padding + v8 list header/footer + bottom inset.
    // Rows are now full-width scan rows, so the old inter-card spacing is gone.
    private static let openedContentVerticalInsets: CGFloat = 92
    private static let notificationMeasuredContentPadding: CGFloat = 8
    private static let notificationEstimatedVerticalInsets: CGFloat = 36
    private static let openedEmptyStateHeight: CGFloat = 200
    /// The tab bar and the space around it, over a tab's measured content.
    private static let agentsTabChromeHeight = NotchCardMetrics.chrome
    /// Breathing room kept between the opened panel and the bottom of the
    /// usable screen.
    private static let openedScreenBottomMargin: CGFloat = 24
    nonisolated private static let fileDragTargetHeight: CGFloat = 104
    private static let questionCardBaseHeight: CGFloat = 110
    private static let questionCardMaxHeight: CGFloat = 420

    private var panel: NotchPanel?
    private var eventMonitors = NotchEventMonitors()
    private var hoverTimer: DispatchWorkItem?
    private var hoverAnchor: NSPoint?
    private var hoverCancelGrace: DispatchWorkItem?
    private var isFileDragNearNotch = false
    private var acceptedCurrentFileDrop = false
    private var fileDragEndGeneration: UInt64 = 0
    private var fileDragPresentationSnapshot: FileDragPresentationSnapshot?
    private var fileDragWatchTask: Task<Void, Never>?
    private var keyDownMonitor: Any?
    /// The pointer, not a click, made the panel key: hand the keyboard back
    /// when it leaves.
    private var pointerMadePanelKey = false
    /// A close is morphing inside the window. Closing resets the surface, tab
    /// and notification state the window's size comes from, and resizing now
    /// would yank the morph's start out from under it. The coordinator sets
    /// this and places the panel once the close has settled.
    var isHoldingFrameForClose = false
    /// The window's step down once the surface in it has shrunk.
    private var settling: (frame: NSRect, work: DispatchWorkItem)?
    /// Lays the open notch out before it opens (`isNotchAboutToOpen`).
    private var preparing: DispatchWorkItem?
    /// The tallest opened content height seen while this tab's cards are
    /// being edited.
    private var editingHeldContentHeight: (tab: IslandTab, height: CGFloat)?
    private var globalScrollMonitor: Any?
    private var localScrollMonitor: Any?
    /// Finger travel of the current two-finger swipe over the closed notch,
    /// and whether it already skipped a track (one skip per gesture).
    private var musicSwipeTravel: CGFloat = 0
    private var musicSwipeFired = false
    /// Hover-open stays off while a swipe is in progress over the pill and a
    /// beat after it (fingers resting on the trackpad would otherwise let
    /// the dwell timer open the notch mid-swipe).
    private var hoverOpenSuppressedUntil: TimeInterval = 0
    private static let swipeHoverSuppression: TimeInterval = 0.9
    /// Last key the panel saw that was not a notification-card command, so
    /// a bare Return can tell "typing into the panel" from "deliberate".
    private var lastUnmappedKeyAt: Date?

    /// Set when the island auto-collapses on mouse-leave; suppresses an
    /// immediate hover-reopen while the cursor lingers over the notch (which
    /// would otherwise interrupt the close animation). Cleared once the cursor
    /// leaves the closed-surface area, so a deliberate re-hover still works.
    private var suppressHoverOpenAfterCollapse = false
    weak var model: AppModel?
    private(set) var notchRect: NSRect = .zero
    // Updated together with notchRect on every placement. Mouse and scroll
    // events shouldn't enumerate displays to recover this geometry.
    private var placedOnNotchedScreen: Bool?
    /// The display the panel was last placed on, which needn't be the one
    /// with the keyboard (`NSScreen.main`).
    private var placedScreenID: String?

    var isVisible: Bool {
        panel?.isVisible == true
    }

    nonisolated static func shouldActivatePanel(for reason: NotchOpenReason?) -> Bool {
        reason == .click
    }

    /// Hovering opens the notch under the pointer, so it takes the keyboard
    /// at once, as the pointer rule would a frame later: Liquid Glass draws
    /// flat in a window without focus, so waiting showed a fill turning into
    /// glass. Notifications, boot and drags still never take it.
    nonisolated static func takesKeyOnOpen(for reason: NotchOpenReason?) -> Bool {
        reason == .hover
    }

    enum PointerKeyFocus: Equatable {
        case keep
        case take
        case handBack
    }

    /// The open notch takes the keyboard while the pointer is on it, so a
    /// card's ⌘Y / ⌘N / Return work, and gives it back when the pointer
    /// leaves. Focus a click gave it stays until the notch closes, and so
    /// does focus in a field the user is typing in.
    nonisolated static func pointerKeyFocus(
        isOpened: Bool,
        pointerOnPanel: Bool,
        isKey: Bool,
        pointerMadeKey: Bool,
        isEditingText: Bool
    ) -> PointerKeyFocus {
        if isOpened && pointerOnPanel {
            return isKey ? .keep : .take
        }
        guard isKey, pointerMadeKey, !isEditingText else { return .keep }
        return .handBack
    }

    nonisolated static func shouldWakePanelForFileDrag(
        pasteboardChangeCountAtMouseDown: Int,
        currentPasteboardChangeCount: Int,
        hasFileURLs: Bool
    ) -> Bool {
        hasFileURLs && currentPasteboardChangeCount != pasteboardChangeCountAtMouseDown
    }

    func availableDisplayOptions() -> [OverlayDisplayOption] {
        OverlayDisplayResolver.availableDisplayOptions()
    }

    private func applyOverlayCollectionBehavior(to panel: NSPanel) {
        // Omit `.fullScreenAuxiliary` so the overlay stays on desktop spaces and
        // does not float above native fullscreen apps.
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .stationary]
    }

    @discardableResult
    func ensurePanel(model: AppModel, preferredScreenID: String?) -> OverlayPlacementDiagnostics? {
        self.model = model
        let panel = self.panel ?? makePanel(model: model)
        self.panel = panel
        applyOverlayCollectionBehavior(to: panel)
        let diagnostics = positionPanel(panel, preferredScreenID: preferredScreenID, animated: false)

        if model.isOverlayDisplayFullscreen {
            setPanelHiddenForFullscreen(true)
        } else {
            setPanelHiddenForFullscreen(false)
            panel.orderFrontRegardless()
        }

        // Called again while the notch is open (a track change, a fullscreen
        // check): only a closed notch lets clicks through, or the open one
        // passed every click to the app behind it.
        let isOpen = model.notchStatus == .opened && !model.isOverlayDisplayFullscreen
        panel.ignoresMouseEvents = !isOpen
        panel.acceptsMouseMovedEvents = isOpen
        startEventMonitoring()
        return diagnostics
    }

    func show(model: AppModel, preferredScreenID: String?) -> OverlayPlacementDiagnostics? {
        self.model = model
        let panel = self.panel ?? makePanel(model: model)
        self.panel = panel
        applyOverlayCollectionBehavior(to: panel)
        let diagnostics = positionPanel(panel, preferredScreenID: preferredScreenID, animated: true)

        if model.isOverlayDisplayFullscreen {
            setPanelHiddenForFullscreen(true)
        } else {
            setPanelHiddenForFullscreen(false)
            presentPanel(panel, activates: Self.shouldActivatePanel(for: model.notchOpenReason))
        }

        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        startEventMonitoring()
        return diagnostics
    }

    func hide() {
        panel?.ignoresMouseEvents = true
        panel?.acceptsMouseMovedEvents = false
    }

    func orderOutPanel() {
        setPanelHiddenForFullscreen(true)
    }

    /// Keeps the panel where swipes between desktops can't move it.
    ///
    /// On the desktops, macOS slid the notch along with every swipe, left an
    /// open notch behind on the desktop the user swiped away from, and
    /// dropped it from desktops after a Mission Control edit without ever
    /// putting it back (re-showing or resetting `collectionBehavior` doesn't
    /// undo that). By default it re-adds the panel to any desktops of its
    /// display it was dropped from. With the opt-in `NotchWindowLayer` on,
    /// the panel lives above every desktop instead (off by default: it takes
    /// the desktop-swipe gesture, #10). Runs on every desktop switch; a
    /// no-op when nothing changed or the panel is ordered out.
    func keepPanelOffDesktops(displays: @autoclosure () -> CGSSpaceQuery.DisplaySpaces?) {
        guard let panel, panel.isVisible, !HarnessHeadless.isActive else { return }
        if NotchWindowLayer.isEnabled {
            // Back on a desktop (macOS re-adds it on some transitions).
            if !CGSSpaceQuery.spaceIDs(forWindow: panel.windowNumber).isEmpty {
                NotchWindowLayer.attach(windowNumber: panel.windowNumber)
            }
            return
        }
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let missing = CGSSpaceQuery.missingSpaces(
            windowSpaces: CGSSpaceQuery.spaceIDs(forWindow: panel.windowNumber),
            displaySpaces: CGSSpaceQuery.spaceIDs(on: FullscreenDisplayDetection.displayUUID(for: screen), in: displays())
        )
        guard !missing.isEmpty else { return }
        CGSSpaceQuery.addWindow(panel.windowNumber, toSpaces: missing)
        panel.orderFrontRegardless()
    }

    func setPanelHiddenForFullscreen(_ hidden: Bool) {
        guard let panel else { return }

        if hidden {
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.acceptsMouseMovedEvents = false
            panel.orderOut(nil)
            stopEventMonitoring()
        } else {
            panel.alphaValue = 1
        }
    }

    func setInteractive(_ interactive: Bool) {
        guard let panel else {
            return
        }

        panel.ignoresMouseEvents = !interactive
        panel.acceptsMouseMovedEvents = interactive

        if interactive {
            guard model?.isOverlayDisplayFullscreen != true else { return }
            setPanelHiddenForFullscreen(false)
            presentPanel(panel, activates: Self.shouldActivatePanel(for: model?.notchOpenReason))
        } else {
            // Closing: the app the user was in gets its keyboard back.
            handBackKeyFocus()
        }
    }

    /// The user is typing in the notch (a reply, a note).
    var isEditingText: Bool { Self.isEditingText(panel?.firstResponder) }

    /// A click inside made the panel key (see `NotchHostingView.mouseDown`):
    /// that focus stays until the notch closes.
    fileprivate func panelBecameKeyByClick() {
        pointerMadePanelKey = false
    }

    private func updatePointerKeyFocus(at screenLocation: NSPoint) {
        guard let panel, let model, !HarnessHeadless.isActive else { return }
        let isOpened = model.notchStatus == .opened
        // Every mouse move lands here: skip the hit test while closed.
        guard isOpened || pointerMadePanelKey else { return }
        let action = Self.pointerKeyFocus(
            isOpened: isOpened,
            pointerOnPanel: isPointInExpandedArea(screenLocation),
            isKey: panel.isKeyWindow,
            pointerMadeKey: pointerMadePanelKey,
            isEditingText: Self.isEditingText(panel.firstResponder)
        )
        switch action {
        case .keep:
            break
        case .take:
            // A .nonactivatingPanel: the user's app stays active, only the
            // keyboard moves. Liquid Glass also shows its key look.
            panel.makeKey()
            pointerMadePanelKey = true
        case .handBack:
            handBackKeyFocus()
        }
    }

    /// A key panel only gives the keyboard back to the app the user was in
    /// by leaving the screen, so order it out and straight back in. Both
    /// land in the same window-server update, so the notch doesn't blink.
    private func handBackKeyFocus() {
        pointerMadePanelKey = false
        guard let panel, panel.isKeyWindow, panel.isVisible, !HarnessHeadless.isActive else { return }
        if NSApp.isActive {
            // NotchTune itself is in front (Settings is open): hand it to
            // that window instead, so a window on another Space can't pull
            // the user over there.
            NSApp.windows.first {
                $0 !== panel && $0.isVisible && $0.isOnActiveSpace && $0.canBecomeKey
            }?.makeKey()
            return
        }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    func reposition(preferredScreenID: String?) -> OverlayPlacementDiagnostics? {
        guard let panel else {
            return placementDiagnostics(preferredScreenID: preferredScreenID)
        }

        return positionPanel(panel, preferredScreenID: preferredScreenID, animated: true)
    }

    func placementDiagnostics(preferredScreenID: String?) -> OverlayPlacementDiagnostics? {
        let panelSize = panel?.frame.size ?? OverlayDisplayResolver.defaultPanelSize
        return OverlayDisplayResolver.diagnostics(preferredScreenID: preferredScreenID, panelSize: panelSize)
    }

    // MARK: - Panel creation

    private func makePanel(model: AppModel) -> NotchPanel {
        let screen = resolveTargetScreen() ?? NSScreen.screens.first
        let windowFrame = screen.map { panelFrame(for: model, on: $0) } ?? .zero

        let panel = NotchPanel(
            contentRect: windowFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .statusBar
        // AppKit's default order-in/out animation scaled the notch ~2% and
        // nudged it off the top edge each time it came back from a
        // fullscreen app's desktop: the notch visibly jumped.
        panel.animationBehavior = .none
        panel.sharingType = .readOnly
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        // Hiding the app (see `AppModel.dropDockIcon`) must not blink the notch.
        panel.canHide = false
        panel.acceptsMouseMovedEvents = false
        // `.stationary` keeps the overlay pinned during the macOS Sonoma+
        // "click wallpaper to reveal desktop" gesture (and Mission Control
        // / Show Desktop). Without it the panel slides off-screen with the
        // user's other windows — on built-in notch displays it disappears
        // below the menu bar, and on external displays it falls out of the
        // top bar entirely.
        applyOverlayCollectionBehavior(to: panel)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.ignoresMouseEvents = true

        let hostingView = NotchHostingView(rootView: IslandPanelView(model: model))
        hostingView.notchController = self
        panel.contentView = hostingView

        if !HarnessHeadless.isActive {
            NotchWindowLayer.attach(windowNumber: panel.windowNumber)
        }

        computeNotchRect(screen: resolveTargetScreen())
        installKeyMonitorIfNeeded()
        return panel
    }

    // MARK: - Notification card keyboard control

    /// Local key monitor for the notification cards (see
    /// `NotificationCardKeyCommand`). It only acts while this panel is key
    /// and a notification card is on screen; everything else, and every key
    /// typed into a card's text field, passes through untouched.
    private func installKeyMonitorIfNeeded() {
        guard keyDownMonitor == nil else { return }
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors run on the main thread.
            nonisolated(unsafe) let keyEvent = event
            let consumed = MainActor.assumeIsolated {
                (self?.consumeSearchKey(keyEvent) ?? false)
                    || (self?.consumeEditorKey(keyEvent) ?? false)
                    || (self?.consumeNotificationCardKey(keyEvent) ?? false)
            }
            return consumed ? nil : event
        }
    }

    /// The search's keys (`handleNotchSearchKey`). ⌘K is only the notch's
    /// while the notch has the keyboard: in any other app it's theirs.
    private func consumeSearchKey(_ event: NSEvent) -> Bool {
        guard let panel, event.window === panel, let model else { return false }
        // An input method's own Return, Escape and arrows.
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        return model.handleNotchSearchKey(
            event.keyCode, event.modifierFlags.intersection([.command, .option, .control, .shift]), isRepeat: event.isARepeat
        )
    }

    /// The usage page's Esc, and the notch editor's keys: Esc steps back out
    /// of it, and in the library the arrows roll the wheel and Return adds
    /// what's in the middle.
    private func consumeEditorKey(_ event: NSEvent) -> Bool {
        guard let panel, event.window === panel, let model else { return false }
        if event.keyCode == 53, model.shownUsagePage != nil { // kVK_Escape
            model.closeUsagePage()
            return true
        }
        guard model.isEditingNotch else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53 { // kVK_Escape
            withAnimation(.smooth(duration: 0.25)) { model.stepBackInNotchEditor() }
            return true
        }
        guard modifiers.isEmpty, let library = model.overlay.library else { return false }
        switch event.keyCode {
        case 123, 126: library.wheel.step(by: -1) // kVK_LeftArrow, kVK_UpArrow
        case 124, 125: library.wheel.step(by: 1) // kVK_RightArrow, kVK_DownArrow
        case 36, 76: library.addCentered() // kVK_Return, kVK_ANSI_KeypadEnter
        default: return false
        }
        return true
    }

    /// Returns `true` when the key ran a card command and must not reach
    /// the responder chain.
    private func consumeNotificationCardKey(_ event: NSEvent) -> Bool {
        guard let panel,
              event.window === panel,
              panel.isKeyWindow,
              let model else {
            return false
        }
        if model.notchStatus == .opened, model.islandSurface == .whatsNew {
            return consumeWhatsNewKey(event, model: model)
        }
        guard let card = model.keyboardNotificationCard else {
            return false
        }

        let now = Date()
        let isEditingText = Self.isEditingText(panel.firstResponder)
        let context = NotificationCardKeyCommand.Context(
            card: card.kind,
            isEditingText: isEditingText,
            cardAge: model.notificationCardAge(now: now),
            timeSinceUnmappedKey: lastUnmappedKeyAt.map { now.timeIntervalSince($0) } ?? .infinity
        )

        guard let command = NotificationCardKeyCommand.resolve(Self.keyInput(from: event), context: context) else {
            if !isEditingText {
                lastUnmappedKeyAt = now
            }
            return false
        }

        guard model.performNotificationCardKeyCommand(command) else {
            return false
        }

        if command == .openReply {
            focusFirstTextFieldSoon()
        }
        return true
    }

    /// What's New, once the pointer or a click has made the notch key:
    /// ← / → between cards, Return for Next / Done, Esc to close.
    private func consumeWhatsNewKey(_ event: NSEvent, model: AppModel) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        switch WhatsNewKey(keyCode: event.keyCode) {
        case .back?: model.whatsNew.back()
        case .next?: model.whatsNew.next()
        case .advance?: model.advanceWhatsNew()
        case .close?: model.closeWhatsNew()
        case nil: return false
        }
        return true
    }

    nonisolated static func keyInput(from event: NSEvent) -> NotificationCardKeyInput {
        keyInput(
            keyCode: event.keyCode,
            characters: event.charactersIgnoringModifiers ?? "",
            modifierFlags: event.modifierFlags,
            isRepeat: event.isARepeat
        )
    }

    nonisolated static func keyInput(
        keyCode: UInt16,
        characters: String,
        modifierFlags: NSEvent.ModifierFlags,
        isRepeat: Bool
    ) -> NotificationCardKeyInput {
        let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: NotificationCardKeyInput.Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        return NotificationCardKeyInput(
            keyCode: keyCode,
            characters: characters,
            modifiers: modifiers,
            isRepeat: isRepeat
        )
    }

    /// A card text field (reply / "Other") is being edited: its field
    /// editor is the panel's first responder.
    private static func isEditingText(_ responder: NSResponder?) -> Bool {
        guard let textView = responder as? NSTextView else { return false }
        return textView.isEditable
    }

    /// ⌘R swaps the toast's action row for the reply field; focus it once
    /// SwiftUI has inserted it so the user can type straight away.
    private func focusFirstTextFieldSoon(attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let panel = self.panel, panel.isKeyWindow else { return }
            if let field = Self.firstEditableTextField(in: panel.contentView) {
                panel.makeFirstResponder(field)
            } else if attempt < 4 {
                self.focusFirstTextFieldSoon(attempt: attempt + 1)
            }
        }
    }

    private static func firstEditableTextField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable, !field.isHidden {
            return field
        }
        for subview in view.subviews {
            if let field = firstEditableTextField(in: subview) {
                return field
            }
        }
        return nil
    }

    // MARK: - Positioning

    @discardableResult
    private func positionPanel(
        _ panel: NSPanel,
        preferredScreenID: String?,
        animated: Bool
    ) -> OverlayPlacementDiagnostics? {
        let targetID = targetScreenID(preferredScreenID: preferredScreenID)
        guard let screen = resolveTargetScreen(preferredScreenID: targetID) else {
            return nil
        }
        placedScreenID = screen.placementID
        // Harness runs and tests size the notch the same on any display.
        let isSmall = !HarnessHeadless.isActive && !HarnessHeadless.isRunningTests
            && AppModel.isSmallDisplay(screen.frame.size)
        if let model, model.isOverlayDisplaySmall != isSmall {
            model.isOverlayDisplaySmall = isSmall
        }

        var windowFrame = panelFrame(for: model, on: screen)
        if HarnessHeadless.isActive {
            // Same size and notch geometry, just parked beyond every display.
            windowFrame.origin.x += HarnessHeadless.offscreenOffsetX
        }

        // The window is ALWAYS opened-size, so the closed↔open morph never
        // resizes it — that transition is pure SwiftUI inside a fixed window.
        // Nor does a new height while it's open (another tab, the session
        // list growing): laying everything out again at every step cost more
        // than a frame has. The window takes the larger of the two sizes once,
        // the surface inside glides to the new one (`OpenSurface`), and the
        // window follows when it's there. Open/close, first present, and
        // display moves still snap instantly (see `shouldAnimateResize`).
        // Placed again on the way there: it's still on its way.
        if let settling, settling.frame != windowFrame || !animated {
            settling.work.cancel()
            self.settling = nil
        }
        if panel.frame == windowFrame {
            publishSurface(for: windowFrame, glides: true)
        } else {
            if isHoldingFrameForClose, Self.isSameDisplayPlacement(panel.frame, windowFrame) {
                // The coordinator re-places the panel when the close settles.
                let held = Self.heldCloseFrame(current: panel.frame, target: windowFrame)
                if held != panel.frame {
                    panel.setFrame(held, display: true)
                }
            } else if animated, shouldAnimateResize(panel: panel, to: windowFrame) {
                publishSurface(for: windowFrame, glides: true)
                let roomy = Self.frameHolding(panel.frame, windowFrame)
                if panel.frame != roomy { panel.setFrame(roomy, display: false) }
                if roomy != windowFrame { settle(panel, to: windowFrame) }
            } else {
                publishSurface(for: windowFrame, glides: false)
                panel.setFrame(windowFrame, display: true)
            }
        }
        computeNotchRect(screen: screen)

        return OverlayDisplayResolver.diagnostics(
            preferredScreenID: targetID,
            panelSize: panel.frame.size
        )
    }

    /// The window's last step, once the surface has shrunk to what it needs.
    private func settle(_ panel: NSPanel, to frame: NSRect) {
        guard settling == nil else { return }
        let work = DispatchWorkItem { [weak self, weak panel] in
            self?.settling = nil
            panel?.setFrame(frame, display: true)
        }
        settling = (frame, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + OpenSurface.settled, execute: work)
    }

    private func publishSurface(for frame: NSRect, glides: Bool) {
        guard let model else { return }
        let insets = panelShadowInsets
        let size = CGSize(width: max(0, frame.width - insets.horizontal * 2), height: max(0, frame.height - insets.bottom))
        guard model.openSurface?.size != size else { return }
        model.openSurface = OpenSurface(size: size, glides: glides)
    }

    /// Both, hanging from the same middle.
    nonisolated static func frameHolding(_ a: NSRect, _ b: NSRect) -> NSRect {
        let width = max(a.width, b.width), height = max(a.height, b.height)
        return NSRect(x: b.midX - width / 2, y: b.maxY - height, width: width, height: height)
    }

    /// The display to place the panel on; nil for the one with the keyboard.
    /// Automatic follows the keyboard, but a notch the user opened by hand
    /// stays under their pointer.
    private func targetScreenID(preferredScreenID: String?) -> String? {
        if let preferredScreenID { return preferredScreenID }
        guard let model, model.notchStatus == .opened,
              Self.staysOnItsDisplay(openedBy: model.notchOpenReason) else { return nil }
        return placedScreenID
    }

    nonisolated static func staysOnItsDisplay(openedBy reason: NotchOpenReason?) -> Bool {
        switch reason {
        case .hover, .click, .drag: true
        case .notification, .boot, nil: false
        }
    }

    /// The panel is on a display it no longer belongs on.
    func isMisplaced(preferredScreenID: String?) -> Bool {
        guard panel != nil, let placedScreenID,
              let target = resolveTargetScreen(preferredScreenID: targetScreenID(preferredScreenID: preferredScreenID))
        else { return false }
        return target.placementID != placedScreenID
    }

    /// The display the notch is on.
    var placedScreen: NSScreen? {
        resolveTargetScreen(preferredScreenID: placedScreenID)
    }

    /// False while a full-screen app has its display.
    var isShowing: Bool { panel?.isVisible == true }
    var windowNumber: Int? { panel.map(\.windowNumber) }

    /// The window during a close: its height stays, since the morph starts
    /// from it, but it widens at once. A notification card's window is
    /// narrower than the pill a close lands on and would crop it; the morph
    /// keeps the card's width regardless (`presentedContentWidth`).
    nonisolated static func heldCloseFrame(current: NSRect, target: NSRect) -> NSRect {
        let width = max(current.width, target.width)
        return NSRect(x: current.midX - width / 2, y: current.minY, width: width, height: current.height)
    }

    /// The width of the panel's content right now.
    var currentContentWidth: CGFloat? {
        panel.map { $0.frame.width - panelShadowInsets.horizontal * 2 }
    }

    /// A resize, not a move to another display (which never waits): the top
    /// edge and centre stay put.
    nonisolated static func isSameDisplayPlacement(_ current: NSRect, _ target: NSRect) -> Bool {
        abs(current.maxY - target.maxY) < 0.5 && abs(current.midX - target.midX) < 0.5
    }

    static let noticeBannerBottomInset: CGFloat = 8
    static let noticeToastBottomInset: CGFloat = 6

    /// A frame change is safe to animate only when the island is already open
    /// and on-screen and *only its height* is changing. That isolates content /
    /// tab height changes (which should morph) from the open/close transition
    /// (which doesn't resize the window), the first present (panel not yet
    /// visible), and display moves (which change width / x) — all of which must
    /// snap instantly.
    private func shouldAnimateResize(panel: NSPanel, to newFrame: NSRect) -> Bool {
        guard panel.isVisible,
              model?.notchStatus == .opened,
              model?.isOverlayDisplayFullscreen != true else {
            return false
        }
        let current = panel.frame
        // Same screen top edge = same display. A toast growing into the full
        // session list changes width too, and that should morph, not snap.
        let staysOnSameScreenTop = abs(current.maxY - newFrame.maxY) < 0.5
        let heightChanges = abs(current.height - newFrame.height) >= 0.5
        let widthChanges = abs(current.width - newFrame.width) >= 0.5
        return staysOnSameScreenTop && (heightChanges || widthChanges)
    }

    private func presentPanel(_ panel: NSPanel, activates: Bool) {
        if HarnessHeadless.isActive {
            panel.orderFrontRegardless()
            return
        }
        if activates {
            pointerMadePanelKey = false
            panel.makeKeyAndOrderFront(nil)
        } else if Self.takesKeyOnOpen(for: model?.notchOpenReason) {
            panel.orderFrontRegardless()
            if !panel.isKeyWindow {
                panel.makeKey()
                // Handed back when the pointer leaves, like any hover focus.
                pointerMadePanelKey = true
            }
        } else {
            // Opening on its own (an agent notification, boot, a file
            // drag) must not take the keyboard: a key .nonactivatingPanel
            // still receives every keystroke, so text typed in another app
            // landed in the notch. It turns key once the pointer is on it
            // (`updatePointerKeyFocus`) or the user clicks it.
            panel.orderFrontRegardless()
        }
    }

    private func computeNotchRect(screen: NSScreen?) {
        placedOnNotchedScreen = screen?.isNotchedScreen
        guard let screen else {
            notchRect = .zero
            return
        }

        // Width tracks the physical cutout (or the simulated one on external
        // displays); height is the drawn closed-pill height for the active
        // density, so the hit area never stands taller than the pill itself.
        let notchWidth = screen.notchSize.width
        let closedHeight = screen.closedIslandHeight(density: model?.islandDensity ?? .regular)
        let screenFrame = screen.frame
        let notchX = screenFrame.midX - notchWidth / 2
        let notchY = screenFrame.maxY - closedHeight
        notchRect = NSRect(x: notchX, y: notchY, width: notchWidth, height: closedHeight)
    }

    private func resolveTargetScreen(preferredScreenID: String? = nil) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }

        if let preferredScreenID,
           let screen = screens.first(where: { $0.placementID == preferredScreenID }) {
            return screen
        }

        return NSScreen.main ?? screens[0]
    }

    // MARK: - Mouse event monitoring

    /// Where the level hangs from the notch while a hand can move it, in
    /// screen coordinates. It's the notch's own, though outside it.
    var levelArea: NSRect?

    private func startEventMonitoring() {
        if model?.disablesOverlayEventMonitoringDuringHarness == true {
            return
        }

        guard !eventMonitors.isActive else { return }

        eventMonitors.start { [weak self] location in
            self?.handleMouseMoved(location)
        } mouseDownHandler: { [weak self] location, windowNumber in
            self?.handleMouseDown(location, inOwnWindow: windowNumber)
        } fileDragHandler: { [weak self] location, mouseDownChangeCount, currentChangeCount, hasFileURLs in
            self?.handleFileDragMoved(
                location,
                pasteboardChangeCountAtMouseDown: mouseDownChangeCount,
                currentPasteboardChangeCount: currentChangeCount,
                hasFileURLs: hasFileURLs
            )
        } fileDragEndedHandler: { [weak self] in
            self?.fileDragEnded()
        }

        // Two-finger swipe over the closed notch skips tracks. Observed only:
        // the scroll still reaches whatever sits under the cursor (usually
        // the menu bar, which ignores it).
        let scrollHandler: @Sendable (NSEvent) -> Void = { [weak self] event in
            guard event.hasPreciseScrollingDeltas else { return }
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            let inverted = event.isDirectionInvertedFromDevice
            let phase = event.phase
            let isMomentum = event.momentumPhase != []
            let location = NSEvent.mouseLocation
            Task { @MainActor in
                self?.handleScroll(
                    at: location, dx: dx, dy: dy, inverted: inverted,
                    phase: phase, isMomentum: isMomentum
                )
            }
        }
        globalScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: scrollHandler)
        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            scrollHandler(event)
            return event
        }
    }

    private func stopEventMonitoring() {
        eventMonitors.stop()
        if let m = globalScrollMonitor { NSEvent.removeMonitor(m) }
        if let m = localScrollMonitor { NSEvent.removeMonitor(m) }
        globalScrollMonitor = nil
        localScrollMonitor = nil
        fileDragWatchTask?.cancel()
        fileDragWatchTask = nil
        stopPreparing()
        model?.notePointerExitedClosedArea()
        cancelHoverOpenImmediately()
    }

    private func handleMouseMoved(_ screenLocation: NSPoint) {
        guard let model else { return }
        guard !model.isOverlayDisplayFullscreen else { return stopPreparing() }

        let inClosedSurfaceArea = isPointInClosedSurfaceArea(screenLocation)

        if inClosedSurfaceArea != model.isMouseInsideClosedArea {
            if inClosedSurfaceArea { model.notePointerInsideClosedArea() }
            else { model.notePointerExitedClosedArea() }
        }

        if model.notchStatus == .closed, inClosedSurfaceArea, NSEvent.pressedMouseButtons == 0 {
            prepareToOpen()
        } else {
            stopPreparing()
        }

        if model.notchStatus == .closed && inClosedSurfaceArea {
            // Only auto-expand on hover if the island is NOT in its auto-hidden "inactive" state.
            // When auto-hidden (peeking), the user must click to expand.
            if !model.shouldCollapseClosedNotch {
                scheduleHoverOpen(at: screenLocation)
            } else {
                cancelHoverOpen()
            }
        } else if model.notchStatus == .closed && !inClosedSurfaceArea {
            cancelHoverOpen()
            // Cursor left the notch after an auto-collapse — re-arm hover-open.
            suppressHoverOpenAfterCollapse = false
        }

        let shouldTrackNotificationPointer = model.notchStatus == .opened
            && model.notchOpenReason == .notification
            && model.showsNotificationCard

        if shouldTrackNotificationPointer || model.shouldAutoCollapseOnMouseLeave {
            if isPointInExpandedArea(screenLocation) || levelArea?.contains(screenLocation) == true {
                model.notePointerInsideIslandSurface()
            } else {
                let wasOpened = model.notchStatus == .opened
                model.handlePointerExitedIslandSurface()
                // If that auto-collapsed the island, don't let the cursor still
                // sitting over the notch immediately re-hover it open mid-close.
                if wasOpened && model.notchStatus != .opened {
                    suppressHoverOpenAfterCollapse = true
                }
            }
        }

        updatePointerKeyFocus(at: screenLocation)
    }

    /// Watches the mouse while the left button is held. AppKit's global event
    /// monitors receive NO mouseDragged events once a drag-and-drop session is
    /// active (the WindowServer drag loop swallows them), so this poll is the
    /// only reliable way to notice a file drag approaching the closed notch.
    /// Runs solely while the button is down; each tick is a changeCount read
    /// until the drag pasteboard actually changes.
    private func beginFileDragWatch() {
        fileDragWatchTask?.cancel()
        let baseline = NSPasteboard(name: .drag).changeCount
        fileDragWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, !Task.isCancelled else { return }
                guard NSEvent.pressedMouseButtons & 1 == 1 else {
                    self.fileDragEnded()
                    self.fileDragWatchTask = nil
                    return
                }
                let pasteboard = NSPasteboard(name: .drag)
                // Stale drag data stays readable BETWEEN drags, so a live drag
                // is "content readable AND changeCount moved past the
                // mouseDown baseline". Finder writes concrete file URLs; Dock
                // stacks / browsers write file promises.
                guard pasteboard.changeCount != baseline else { continue }
                let canReadURLs = pasteboard.canReadObject(
                    forClasses: [NSURL.self],
                    options: [.urlReadingFileURLsOnly: true]
                )
                let canReadPromises = pasteboard.canReadObject(
                    forClasses: [NSFilePromiseReceiver.self]
                )
                guard canReadURLs || canReadPromises else { continue }
                _ = self.updateFileDrag(screenLocation: NSEvent.mouseLocation, hasFileURLs: true)
            }
        }
    }

    /// `windowNumber` is the window of ours that got the click; nil when
    /// another app did.
    func handleMouseDown(_ screenLocation: NSPoint, inOwnWindow windowNumber: Int?) {
        guard let model else { return }
        guard !model.isOverlayDisplayFullscreen else { return }
        // The level's own: no click beside the notch.
        if levelArea?.contains(screenLocation) == true { return }

        beginFileDragWatch()

        let inClosedSurfaceArea = isPointInClosedSurfaceArea(screenLocation)

        if model.notchStatus == .closed && inClosedSurfaceArea {
            cancelHoverOpenImmediately()
            if isPointOnClosedMusicArt(screenLocation) {
                model.playerManager.togglePlayPause()
                NotchHaptics.play(.playPause)
                return
            }
            model.notchOpen(reason: .click)
        } else if model.notchStatus == .opened {
            if !isPointInExpandedArea(screenLocation) {
                // Onboarding's live appearance preview pins the island open —
                // clicks in the wizard window must not collapse it.
                guard !model.overlay.keepsIslandOpenForPreview else { return }
                model.notchClose()
                if Self.swallowedClick(inOwnWindow: windowNumber, panelNumber: panel?.windowNumber) {
                    repostMouseDown(at: screenLocation)
                }
            } else if model.notchOpenReason != .click, !isNotificationMode(model) {
                // Passive hover/drag opens do not make the non-activating panel
                // key. Promote an intentional inside click before SwiftUI
                // handles it so text fields and editors can receive focus.
                // Not a card: it would turn into the session list under the
                // pressed button, which then never fired. The click itself
                // gives the panel the keyboard (`NotchHostingView.mouseDown`).
                model.notchOpen(reason: .click, surface: model.islandSurface)
            }
        }
    }

    // MARK: - Closed-notch music controls

    /// Finger travel (points) a horizontal swipe needs before it skips.
    private static let musicSwipeThreshold: CGFloat = 50

    /// The album art sits at the leading end of the closed music pill: the
    /// left wing on a MacBook, the first ~pill-height on an external display.
    /// A click there plays / pauses instead of opening the notch.
    private func isPointOnClosedMusicArt(_ point: NSPoint) -> Bool {
        guard let model,
              model.shouldShowCompactMusicView,
              model.musicNotificationTrack == nil,
              let closedRect = closedSurfaceRect(for: model),
              Self.rectContainsIncludingEdges(closedRect, point: point) else {
            return false
        }
        let isNotched = panel?.screen?.isNotchedScreen ?? false
        let artZoneMaxX = isNotched ? notchRect.minX : closedRect.minX + closedRect.height + 8
        return point.x < artZoneMaxX
    }

    private func handleScroll(
        at location: NSPoint,
        dx: CGFloat,
        dy: CGFloat,
        inverted: Bool,
        phase: NSEvent.Phase,
        isMomentum: Bool
    ) {
        if phase.contains(.began) || phase.contains(.mayBegin) {
            musicSwipeTravel = 0
            musicSwipeFired = false
        }
        // This runs for every scroll event anywhere on the Mac: keep the
        // cheap checks (and the hit test) ahead of `isRunning`, which scans
        // NSWorkspace's running applications.
        guard !isMomentum,
              let model,
              model.notchStatus == .closed,
              !model.isOverlayDisplayFullscreen,
              // The level's own: a swipe there turns it, and skips no song.
              levelArea?.contains(location) != true,
              isPointInClosedSurfaceArea(location) else {
            return
        }

        // Any scrolling over the pill is a swipe, not a hover: never let the
        // dwell timer open the notch mid-swipe, music or not.
        cancelHoverOpenImmediately()
        hoverOpenSuppressedUntil = ProcessInfo.processInfo.systemUptime + Self.swipeHoverSuppression

        guard model.playerManager.isMusicEnabled,
              !model.playerManager.track.isEmpty(),
              model.playerManager.isRunning,
              abs(dx) > abs(dy) else { return }

        // Finger direction regardless of the natural-scrolling setting.
        musicSwipeTravel += inverted ? dx : -dx
        guard !musicSwipeFired, abs(musicSwipeTravel) >= Self.musicSwipeThreshold else { return }
        musicSwipeFired = true
        // Feedback first: it marks the coming track change as the swipe's.
        if musicSwipeTravel < 0 {
            model.showMusicSkipFeedback(.next)
            model.playerManager.nextTrack()
        } else {
            model.showMusicSkipFeedback(.previous)
            model.playerManager.previousTrack()
        }
        NotchHaptics.play(.skip)
    }

    // MARK: - File drag shelf

    private func handleFileDragMoved(
        _ screenLocation: NSPoint,
        pasteboardChangeCountAtMouseDown: Int,
        currentPasteboardChangeCount: Int,
        hasFileURLs: Bool
    ) {
        guard Self.shouldWakePanelForFileDrag(
            pasteboardChangeCountAtMouseDown: pasteboardChangeCountAtMouseDown,
            currentPasteboardChangeCount: currentPasteboardChangeCount,
            hasFileURLs: hasFileURLs
        ) else { return }

        // Closed panels are click-through, so AppKit cannot route the first
        // native draggingEntered callback to the hosting view. Wake the panel
        // from global drag motion; subsequent updates and the drop itself are
        // still validated by NotchHostingView's NSDraggingDestination methods.
        _ = updateFileDrag(screenLocation: screenLocation, hasFileURLs: true)
    }

    fileprivate func updateFileDrag(screenLocation: NSPoint, hasFileURLs: Bool) -> Bool {
        // The open Shelf takes the drop itself (see `openFileShelf`).
        if openFileShelf != nil { return true }
        guard let model, !model.isOverlayDisplayFullscreen, hasFileURLs, fileShelf != nil else { return false }

        guard let closedRect = closedSurfaceRect(for: model) else { return false }

        let activationRect = Self.fileDragActivationRect(closedSurfaceRect: closedRect)
        let retentionRect = Self.fileDragRetentionRect(
            notchRect: notchRect,
            openedWidth: openedPanelWidth(for: placedScreen)
        )
        let isInsideTarget = Self.shouldPresentFileDragTarget(
            hasFileURLs: hasFileURLs,
            screenLocation: screenLocation,
            activationRect: activationRect,
            retentionRect: retentionRect,
            isAlreadyPresenting: isFileDragNearNotch
        )

        guard isInsideTarget else {
            if isFileDragNearNotch {
                fileDragEndGeneration &+= 1
                restoreStateBeforeFileDrag()
                isFileDragNearNotch = false
                acceptedCurrentFileDrop = false
            }
            // Approach phase: the drag is near but not on the notch. Hint that
            // the shelf is ready instead of opening.
            let hintRect = Self.fileDragHintRect(closedSurfaceRect: closedRect)
            let inHintZone = Self.rectContainsIncludingEdges(hintRect, point: screenLocation)
            setFileDragHint(model.notchStatus == .closed && inHintZone)
            return false
        }

        setFileDragHint(false)
        fileDragEndGeneration &+= 1
        guard !isFileDragNearNotch else { return true }

        isFileDragNearNotch = true
        acceptedCurrentFileDrop = false
        presentFileDragTarget()
        return true
    }

    /// Toggle the closed pill's "ready to catch this file" hint.
    private func setFileDragHint(_ active: Bool) {
        guard let model, model.isFileDragHintReady != active else { return }
        model.isFileDragHintReady = active
    }

    /// Where dropped files go. With the Shelf tab or its Files turned off,
    /// the notch doesn't catch file drags at all: no opening, no hint.
    var fileShelf: FileShelfModule? {
        guard let model, model.isTabVisible(.shelf), model.tools.running.contains(.fileShelf) else { return nil }
        return model.tools.module(.fileShelf) as? FileShelfModule
    }

    /// The Shelf while the notch is open on it: it takes links and text too,
    /// and shows where they'll land.
    fileprivate var openFileShelf: FileShelfModule? {
        guard let model, model.notchStatus == .opened, model.notchOpenReason != .drag,
              model.islandActiveTab == .shelf else { return nil }
        return fileShelf
    }

    fileprivate func fileDragExited() {
        setFileDragHint(false)
        guard isFileDragNearNotch else { return }
        fileDragEndGeneration &+= 1
        if !acceptedCurrentFileDrop {
            restoreStateBeforeFileDrag()
        }
        isFileDragNearNotch = false
        acceptedCurrentFileDrop = false
        fileDragPresentationSnapshot = nil
    }

    fileprivate func fileDragEnded() {
        setFileDragHint(false)
        guard isFileDragNearNotch else { return }
        fileDragEndGeneration &+= 1
        let generation = fileDragEndGeneration

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, generation == self.fileDragEndGeneration else { return }
            if !self.acceptedCurrentFileDrop,
               self.model?.notchOpenReason == .drag {
                self.restoreStateBeforeFileDrag()
            }
            self.isFileDragNearNotch = false
            self.acceptedCurrentFileDrop = false
            self.fileDragPresentationSnapshot = nil
        }
    }

    func presentFileDragTarget() {
        guard let model, fileShelf != nil else { return }
        if fileDragPresentationSnapshot == nil {
            fileDragPresentationSnapshot = FileDragPresentationSnapshot(
                notchStatus: model.notchStatus,
                openReason: model.notchOpenReason,
                surface: model.islandSurface,
                activeTab: model.islandActiveTab
            )
        }
        model.notchOpen(reason: .drag, surface: model.islandSurface)
    }

    func restoreStateBeforeFileDrag() {
        guard let model, let snapshot = fileDragPresentationSnapshot else { return }
        fileDragPresentationSnapshot = nil
        model.islandActiveTab = snapshot.activeTab

        if snapshot.notchStatus == .opened {
            model.notchOpen(
                reason: snapshot.openReason ?? .click,
                surface: snapshot.surface
            )
        } else {
            model.notchClose()
        }
    }

    /// A drop on the notch that opened for it: the Shelf takes the files,
    /// promised ones included, and the notch stays open on them.
    func acceptDrop(_ pasteboard: NSPasteboard) -> Bool {
        guard let model, model.notchOpenReason == .drag, let shelf = fileShelf, shelf.accept(pasteboard) else { return false }
        acceptedCurrentFileDrop = true
        fileDragEndGeneration &+= 1
        fileDragPresentationSnapshot = nil
        model.islandActiveTab = .shelf
        model.notchOpen(reason: .click)
        return true
    }

    // MARK: - Hover expansion

    /// Grace period before a hover-open timer is cancelled.  Prevents
    /// mouse jitter at the notch edge from resetting the delay.
    private static let hoverCancelGracePeriod: TimeInterval = 0.1

    /// The cursor must REST on the pill to open it: moving farther than this
    /// from where the dwell started restarts the timer, so a cursor sweeping
    /// across the (sometimes wide) pill on its way to the menu bar or a tab
    /// strip never opens it.
    nonisolated private static let hoverStillnessRadius: CGFloat = 24

    /// A pointer that stays on the pill is about to open it, by resting or
    /// with a click: what it opens on is laid out in the meantime, so the
    /// first frame of the opening has nothing left to build.
    private static let prepareDelay: TimeInterval = 0.08

    private func prepareToOpen() {
        guard preparing == nil, let model, !model.isNotchAboutToOpen else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.preparing = nil
            guard let self, let model = self.model, model.notchStatus == .closed,
                  !model.isOverlayDisplayFullscreen, NSEvent.pressedMouseButtons == 0,
                  self.isPointInClosedSurfaceArea(NSEvent.mouseLocation) else { return }
            model.isNotchAboutToOpen = true
        }
        preparing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.prepareDelay, execute: work)
    }

    private func stopPreparing() {
        preparing?.cancel()
        preparing = nil
        if model?.isNotchAboutToOpen == true { model?.isNotchAboutToOpen = false }
    }

    private func scheduleHoverOpen(at point: NSPoint) {
        // Suppressed right after an auto-collapse until the cursor leaves the
        // notch, so a lingering cursor doesn't interrupt the close animation.
        guard !suppressHoverOpenAfterCollapse else { return }
        guard ProcessInfo.processInfo.systemUptime >= hoverOpenSuppressedUntil else {
            cancelHoverOpenImmediately()
            return
        }

        // Mouse re-entered during grace period — just revoke the cancel.
        hoverCancelGrace?.cancel()
        hoverCancelGrace = nil

        guard let model, let delay = model.hoverOpenMode.delay else {
            cancelHoverOpenImmediately()
            return
        }

        // Dragging a window or selecting text along the top edge.
        guard NSEvent.pressedMouseButtons == 0 else {
            cancelHoverOpenImmediately()
            return
        }

        if hoverTimer != nil {
            guard let anchor = hoverAnchor,
                  hypot(point.x - anchor.x, point.y - anchor.y) > Self.hoverStillnessRadius else {
                return
            }
            hoverTimer?.cancel()
            hoverTimer = nil
        }
        hoverAnchor = point

        let item = DispatchWorkItem { [weak self] in
            guard let self, let model = self.model else { return }
            self.hoverTimer = nil
            self.performHoverOpen(model, anchor: point)
        }

        hoverTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // The last move may still be throttled, or the exit grace may still
    // be running. Check the real pointer before taking keyboard focus.
    nonisolated static func hoverStillValid(
        anchor: NSPoint, pointer: NSPoint, inside: Bool, buttons: Int
    ) -> Bool {
        inside && buttons == 0 && hypot(pointer.x - anchor.x, pointer.y - anchor.y) <= hoverStillnessRadius
    }

    private func performHoverOpen(_ model: AppModel, anchor: NSPoint) {
        let pointer = NSEvent.mouseLocation
        guard model.notchStatus == .closed, model.hoverOpenMode.delay != nil,
              Self.hoverStillValid(anchor: anchor, pointer: pointer, inside: isPointInClosedSurfaceArea(pointer),
                                   buttons: NSEvent.pressedMouseButtons),
              !model.shouldCollapseClosedNotch else { return }

        NotchHaptics.play(.hoverOpen)

        model.notchOpen(reason: .hover)
    }

    private func cancelHoverOpen() {
        guard hoverTimer != nil else { return }

        // Don't cancel immediately — allow a short grace period so that
        // mouse jitter at the notch edge doesn't restart the timer.
        guard hoverCancelGrace == nil else { return }

        let grace = DispatchWorkItem { [weak self] in
            self?.hoverTimer?.cancel()
            self?.hoverTimer = nil
            self?.hoverCancelGrace = nil
        }

        hoverCancelGrace = grace
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.hoverCancelGracePeriod,
            execute: grace
        )
    }

    /// Cancel without grace period — used for click-to-open where the
    /// hover timer must not fire after the click already opened the panel.
    private func cancelHoverOpenImmediately() {
        hoverCancelGrace?.cancel()
        hoverCancelGrace = nil
        hoverTimer?.cancel()
        hoverTimer = nil
    }

    // MARK: - Hit testing geometry

    func isPointInClosedSurfaceArea(_ screenPoint: NSPoint) -> Bool {
        guard let model else { return false }

        if let closedSurfaceRect = closedSurfaceRect(for: model) {
            return Self.rectContainsIncludingEdges(closedSurfaceRect, point: screenPoint)
        }

        let expandedNotch = notchRect.insetBy(dx: -20, dy: -10)
        return Self.rectContainsIncludingEdges(expandedNotch, point: screenPoint)
    }

    func isPointInExpandedArea(_ screenPoint: NSPoint) -> Bool {
        guard let model, model.notchStatus == .opened else {
            return isPointInClosedSurfaceArea(screenPoint)
        }

        guard let panel else {
            return false
        }

        // The window is always at opened size, but the visible content area
        // is the inner content rect (excluding shadow insets).
        guard let contentRect = contentRect(for: model, in: panel.frame) else {
            return false
        }

        return Self.rectContainsIncludingEdges(contentRect, point: screenPoint)
    }

    func openedPanelWidth(for screen: NSScreen?) -> CGFloat {
        guard let screen else { return Self.preferredTopBarOpenedPanelWidth }
        let preferredWidth = screen.safeAreaInsets.top > 0
            ? Self.preferredNotchOpenedPanelWidth
            : Self.preferredTopBarOpenedPanelWidth
        return max(360, min(preferredWidth, screen.visibleFrame.width - 32))
    }

    func notificationPanelWidth(for screen: NSScreen?) -> CGFloat {
        guard let screen else {
            return Self.preferredNotificationPanelWidth
        }

        return min(Self.preferredNotificationPanelWidth, screen.visibleFrame.width - 32)
    }

    func contentRect(for model: AppModel, in bounds: NSRect) -> NSRect? {
        let insets = panelShadowInsets
        return NSRect(
            x: bounds.minX + insets.horizontal,
            y: bounds.minY + insets.bottom,
            width: max(0, bounds.width - (insets.horizontal * 2)),
            height: max(0, bounds.height - insets.bottom)
        )
    }

    nonisolated static func closedSurfaceRect(
        notchRect: NSRect,
        closedWidth: CGFloat
    ) -> NSRect {
        let cx = notchRect.midX
        return NSRect(
            x: cx - closedWidth / 2,
            y: notchRect.minY,
            width: closedWidth,
            height: notchRect.height
        )
    }

    nonisolated static func rectContainsIncludingEdges(_ rect: NSRect, point: NSPoint) -> Bool {
        point.x >= rect.minX
            && point.x <= rect.maxX
            && point.y >= rect.minY
            && point.y <= rect.maxY
    }

    /// The hit zone that actually opens the drop target: the closed surface
    /// itself plus a small tolerance so edge pixels still count.
    nonisolated static func fileDragActivationRect(closedSurfaceRect: NSRect) -> NSRect {
        closedSurfaceRect.insetBy(dx: -6, dy: -4)
    }

    /// The approach zone around the notch. A file drag inside it makes the
    /// closed pill hint (nudge + slight grow) that it's ready to catch the
    /// file, WITHOUT opening — only the activation rect opens.
    nonisolated static func fileDragHintRect(closedSurfaceRect: NSRect) -> NSRect {
        closedSurfaceRect.insetBy(dx: -96, dy: -64)
    }

    nonisolated static func shouldPresentFileDragTarget(
        hasFileURLs: Bool,
        screenLocation: NSPoint,
        activationRect: NSRect,
        retentionRect: NSRect,
        isAlreadyPresenting: Bool
    ) -> Bool {
        guard hasFileURLs else { return false }
        return rectContainsIncludingEdges(activationRect, point: screenLocation)
            || (isAlreadyPresenting
                && rectContainsIncludingEdges(retentionRect, point: screenLocation))
    }

    /// Where an active file drag keeps the drop target open: the whole drawn
    /// surface — the closed strip (`notchRect.height`) PLUS the drop box under
    /// it. It used to stop `fileDragTargetHeight` below the top edge, short of
    /// the box's lower part, so moving the file onto "Throw anything in"
    /// closed the target before it could be dropped.
    nonisolated static func fileDragRetentionRect(
        notchRect: NSRect,
        openedWidth: CGFloat
    ) -> NSRect {
        let height = notchRect.height + fileDragTargetHeight
        return NSRect(
            x: notchRect.midX - openedWidth / 2,
            y: notchRect.maxY - height,
            width: openedWidth,
            height: height
        )
    }

    /// Hit-area width of the v6 closed pill.
    ///
    /// - On a MacBook (physical notch present) the pill is locked to
    ///   `44 + notchWidth + 44`, per the v6 design spec.
    /// - On an external display the width is content-driven; we return a
    ///   generous fixed hit-area so hover / click detection works without
    ///   the controller having to introspect live session state.
    nonisolated static func closedPanelWidth(
        notchWidth: CGFloat,
        isNotchedDisplay: Bool,
        metrics: IslandChromeMetrics = .regular
    ) -> CGFloat {
        isNotchedDisplay ? notchWidth + (metrics.notchedClosedWingReserve() * 2) : 360
    }

    private func closedSurfaceRect(for model: AppModel) -> NSRect? {
        guard let placedOnNotchedScreen else { return nil }
        let baseWidth = Self.closedPanelWidth(
            notchWidth: notchRect.width, isNotchedDisplay: placedOnNotchedScreen,
            metrics: .metrics(for: model.islandDensity)
        )

        // The drawn pill can be wider than the estimate (live activity, music
        // notification); follow it so the widened wings stay hoverable.
        let closedWidth = max(baseWidth, model.measuredClosedSurfaceWidth)
        return Self.closedSurfaceRect(
            notchRect: notchRect,
            closedWidth: closedWidth
        )
    }

    private func panelFrame(for model: AppModel?, on screen: NSScreen) -> NSRect {
        let size = panelSize(for: model, on: screen)
        return NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// Always returns the maximum (opened) panel size so the window never
    /// needs to resize.  All visual transitions are driven purely by SwiftUI
    /// inside this fixed-size window.
    private func panelSize(for model: AppModel?, on screen: NSScreen) -> CGSize {
        let insets = panelShadowInsets

        guard let model else {
            return CGSize(
                width: openedPanelWidth(for: screen) + Self.openedContentWidthPadding + (insets.horizontal * 2),
                height: screen.closedIslandHeight(density: .regular) + Self.openedEmptyStateHeight + Self.openedContentBottomPadding + insets.bottom
            )
        }

        // What's New keeps the toast width whether it opened by itself or
        // a click inside made it the user's.
        let isNotification = isNotificationMode(model) || model.islandSurface == .whatsNew
        let panelWidth = isNotification
            ? notificationPanelWidth(for: screen)
            : openedPanelWidth(for: screen)
        let closedHeight = screen.closedIslandHeight(density: model.islandDensity)
        var contentHeight = openedContentHeight(for: model, on: screen)
        contentHeight = heldContentHeightWhileEditing(contentHeight, model: model)
        if !isNotification {
            // The window hangs from the top edge: a long session list must
            // not push it past the bottom of the screen (notifications have
            // their own, smaller budget).
            contentHeight = min(contentHeight, Self.maxOpenedContentHeight(
                availableHeight: Self.availableHeightBelowTop(of: screen),
                closedHeight: closedHeight,
                bottomInset: insets.bottom
            ))
        }
        // Use at least the empty-state height so the window doesn't shrink
        // when sessions come and go while opened. Notifications are the
        // exception: a toast is exactly as tall as its content. So is the
        // file-drop box, which must match `fileDragRetentionRect` — the floor
        // stretched it to 200pt, past the area that keeps it open.
        // And so is a tab of cards, or there'd be more under few of them than
        // under many.
        let minimumHeight = isNotification || model.notchOpenReason == .drag || model.islandActiveTab != .agents
            ? 0
            : Self.openedEmptyStateHeight
        let height = closedHeight + max(contentHeight, minimumHeight) + Self.openedContentBottomPadding + insets.bottom

        return CGSize(
            width: panelWidth + Self.openedContentWidthPadding + (insets.horizontal * 2),
            height: height
        )
    }

    /// The tallest a tab of cards gets: 608, a little more while it's edited
    /// (the way into the library is under the cards), if the screen has room.
    private func cardsHeightCap(on screen: NSScreen) -> CGFloat {
        max(528, min(model?.isEditingNotch == true ? 678 : 608, screen.visibleFrame.height - 120))
    }

    /// While a tab's cards are being edited the window only grows: taking a
    /// card away or moving one can drop a row, but the panel mustn't shrink
    /// under a drag. Another tab, the library or a widget's options start
    /// over at their own height, and so does leaving the editor.
    private func heldContentHeightWhileEditing(_ height: CGFloat, model: AppModel) -> CGFloat {
        guard model.isArrangingNotch else {
            editingHeldContentHeight = nil
            return height
        }
        let tab = model.islandActiveTab
        let held = editingHeldContentHeight.flatMap { $0.tab == tab ? max(height, $0.height) : nil } ?? height
        editingHeldContentHeight = (tab, held)
        return held
    }

    /// Constant insets — always opened size since the window never shrinks.
    /// Tallest the opened (browsing) content may be: everything below the
    /// closed strip has to end above the bottom of the usable screen. Never
    /// below the empty-state height.
    static func maxOpenedContentHeight(
        availableHeight: CGFloat,
        closedHeight: CGFloat,
        bottomInset: CGFloat
    ) -> CGFloat {
        let budget = availableHeight - closedHeight - openedContentBottomPadding
            - bottomInset - openedScreenBottomMargin
        return max(openedEmptyStateHeight, budget.rounded(.down))
    }

    /// From the top of the screen down to the top of the Dock (or the
    /// screen's bottom edge when the Dock lives elsewhere / hides).
    private static func availableHeightBelowTop(of screen: NSScreen) -> CGFloat {
        screen.frame.maxY - screen.visibleFrame.minY
    }

    /// Height the Agents tab's measured list (`measuredAgentsContentHeight`)
    /// may reach before the window would run off the screen; past it the
    /// list has to scroll. `nil` before there is a target screen.
    func agentsContentHeightCap() -> CGFloat? {
        guard let model, let screen = placedScreen else { return nil }
        return Self.maxOpenedContentHeight(
            availableHeight: Self.availableHeightBelowTop(of: screen),
            closedHeight: screen.closedIslandHeight(density: model.islandDensity),
            bottomInset: panelShadowInsets.bottom
        ) - Self.agentsTabChromeHeight
    }

    /// Test seam: the opened panel's size on `screen` for the current model.
    func openedPanelSizeForTests(on screen: NSScreen) -> CGSize {
        panelSize(for: model, on: screen)
    }

    private var panelShadowInsets: (horizontal: CGFloat, bottom: CGFloat) {
        (
            horizontal: IslandChromeMetrics.openedShadowHorizontalInset,
            bottom: IslandChromeMetrics.openedShadowBottomInset
        )
    }

    private func isNotificationMode(_ model: AppModel) -> Bool {
        model.notchOpenReason == .notification && model.islandSurface.isNotificationCard
    }

    /// A notice's banner sits above whatever the panel shows; on its own it
    /// is the whole toast.
    private func openedContentHeight(for model: AppModel, on screen: NSScreen) -> CGFloat {
        if model.islandSurface == .notice {
            return NoticeBanner.height(for: model.notice) + Self.noticeToastBottomInset
        }
        if model.islandSurface == .whatsNew {
            return WhatsNewCardView.height + WhatsNewCardView.bottomInset
        }
        let banner = model.notice == nil || isNotificationMode(model) || model.notchOpenReason == .drag
            ? 0
            : NoticeBanner.height(for: model.notice) + Self.noticeBannerBottomInset
        return panelContentHeight(for: model, on: screen) + banner
    }

    private func panelContentHeight(for model: AppModel, on screen: NSScreen) -> CGFloat {
        let actionableID = model.islandSurface.sessionID
        let isNotificationMode = isNotificationMode(model)

        if model.notchOpenReason == .drag {
            return Self.fileDragTargetHeight
        }

        if isNotificationMode {
            let session = actionableID.flatMap { model.state.session(id: $0) }
            let cap = NotificationSurfaceMetrics.maxContentHeight(
                screenHeight: screen.frame.height,
                notchHeight: screen.closedIslandHeight(density: model.islandDensity),
                phase: session?.phase
            )
            // No tab bar in notification mode; the card starts under the notch.
            // Use the SwiftUI-measured height when available (accurate after the
            // first render).
            if model.measuredNotificationContentHeight > 0 {
                return min(cap, model.measuredNotificationContentHeight + Self.notificationMeasuredContentPadding)
            }
            // First render: estimate from the session's content so the initial
            // window is close to the final size. This avoids a blank panel flash
            // and reduces the chance of a measurement→reposition cycle.
            if let session {
                if session.phase == .completed {
                    let estimate = CompletionToastView.estimatedHeight(
                        for: session,
                        contentWidth: notificationPanelWidth(for: screen)
                    )
                    return min(cap, estimate + Self.notificationMeasuredContentPadding)
                }
                let rowHeight = session.estimatedIslandRowHeight(at: Date.now)
                let bodyHeight = actionableBodyHeight(for: session, model: model)
                return min(cap, rowHeight + bodyHeight + Self.notificationEstimatedVerticalInsets)
            }
            return min(cap, 160)
        }

        if model.overlay.search != nil {
            return NotchSearchView.height + Self.agentsTabChromeHeight
        }

        if model.isEditingNotch, model.overlay.editorPage == .library {
            return NotchLibraryView.height + Self.agentsTabChromeHeight
        }

        if model.shownUsagePage != nil {
            // About right until SwiftUI has measured it.
            let height = model.measuredUsagePageHeight > 0 ? model.measuredUsagePageHeight : 340
            return min(cardsHeightCap(on: screen), height + Self.agentsTabChromeHeight)
        }

        if model.islandActiveTab == .mirror {
            // Worked out, not measured: the picture fills whatever height the
            // window gives it, so Expand animates as one window resize.
            // Before the first layout, assume the usual side insets.
            let width = model.mirror.layoutWidth > 0
                ? model.mirror.layoutWidth
                : openedPanelWidth(for: screen) - 2 * 16
            return MirrorPanelView.contentHeight(
                width: width,
                isExpanded: model.mirror.isExpanded,
                cap: agentsContentHeightCap()
            ) + Self.agentsTabChromeHeight
        }

        if model.islandActiveTab == .music {
            // Music content height:
            // 8 over the cover, the cover, what's under it and the bar. The
            // cards under it keep the 8 between them and the cover.
            return NotchCardMetrics.cover + 8 + NotchCardMetrics.edge + Self.agentsTabChromeHeight
                + (model.measuredMusicSlotHeight > 0 ? 8 + model.measuredMusicSlotHeight : 0)
        }

        if model.islandActiveTab == .system {
            if model.measuredSystemContentHeight > 0 {
                // Vitals is a dashboard: let it grow past the other tabs' cap
                // when the screen has room for it.
                let cap = cardsHeightCap(on: screen)
                return min(cap, model.measuredSystemContentHeight + Self.agentsTabChromeHeight)
            }
            // First open, before SwiftUI has measured it: the usual layout
            // (four vitals tiles, two fans, one or two disks).
            return 440
        }

        if model.islandActiveTab == .gadgets {
            if model.measuredGadgetsContentHeight > 0 {
                // Vitals' cap: a desk full of devices can use a tall screen.
                let cap = cardsHeightCap(on: screen)
                return min(cap, model.measuredGadgetsContentHeight + Self.agentsTabChromeHeight)
            }
            // First open, before SwiftUI has measured it: the AirPods card,
            // Better mic audio and a few devices.
            return 360
        }

        if [.tools, .shelf, .dotStudio].contains(model.islandActiveTab) {
            guard let height = model.measuredToolContentHeights[model.islandActiveTab], height > 0 else { return 300 }
            let cap = cardsHeightCap(on: screen)
            return min(cap, height + Self.agentsTabChromeHeight)
        }

        let now = Date.now
        let visibleSessions = model.islandListSessions

        if visibleSessions.isEmpty {
            // The meeting banner sits above the empty state: 8pt of padding
            // over it and the stack's 8pt spacing under it.
            let banner = model.calendar.headsUp == nil ? 0 : MeetingHeadsUpBanner.height + 16
            return Self.openedEmptyStateHeight + banner + model.measuredAgentsSlotHeight
        }

        if model.islandActiveTab == .agents, model.measuredAgentsContentHeight > 0 {
            // Agents tab uses measured height + tab bar height + notch header height
            return model.measuredAgentsContentHeight + Self.agentsTabChromeHeight
        }

        let rowHeights = visibleSessions.map { session -> CGFloat in
            if session.id == actionableID {
                return session.estimatedIslandRowHeight(at: now)
                    + actionableBodyHeight(for: session, model: model)
            }
            return session.estimatedIslandRowHeight(at: now)
        }

        let rowsHeight = rowHeights.reduce(CGFloat.zero, +)
        let spacingHeight = CGFloat(max(0, rowHeights.count - 1)) * Self.openedRowSpacing
        let listHeight = rowsHeight + spacingHeight
        
        return listHeight + Self.openedContentVerticalInsets
    }

    /// Additional height for the actionable session's inline action area.
    private func actionableBodyHeight(for session: AgentSession, model: AppModel) -> CGFloat {
        switch session.phase {
        case .waitingForApproval:
            return 118
        case .waitingForAnswer:
            return questionCardHeight(for: session.questionPrompt) - 44
        case .completed:
            return completionBodyHeight(for: session, model: model)
        case .running:
            return 0
        }
    }

    /// Height of the inline completion expansion area (not the old full-card height).
    private func completionBodyHeight(for session: AgentSession, model: AppModel) -> CGFloat {
        let headerHeight: CGFloat = 44

        let text = (session.completionAssistantMessageText ?? session.summary)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else {
            return headerHeight
        }

        let availableWidth = Self.preferredNotificationPanelWidth - 96
        let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        let textSize = (text as NSString).boundingRect(
            with: NSSize(width: availableWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let markdownHeight = min(260, ceil(textSize.height) + 20)
        // Reply input: divider (1) + input bar padding+content (~52)
        let replyInputHeight: CGFloat = TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled) ? 53 : 0
        return headerHeight + 1 + markdownHeight + replyInputHeight
    }

    /// Estimates the question card height based on prompt content (question count,
    /// option count per question, and whether the prompt title is shown).
    private func questionCardHeight(for prompt: QuestionPrompt?) -> CGFloat {
        guard let prompt else {
            return Self.questionCardBaseHeight
        }

        let questions = prompt.questions.isEmpty && !prompt.options.isEmpty
            ? [
                QuestionPromptItem(
                    question: prompt.title,
                    header: "",
                    options: prompt.options.map { QuestionOption(label: $0) }
                ),
            ]
            : prompt.questions

        guard !questions.isEmpty else {
            return Self.questionCardBaseHeight
        }

        // Card chrome: outer padding + submit button.
        // When the prompt title is suppressed (single question whose title
        // matches the question text), reduce chrome because the body carries it.
        let titleSuppressed = questions.count == 1
            && prompt.title == questions.first?.question
        let chromeHeight: CGFloat = titleSuppressed ? 82 : 102
        var contentHeight: CGFloat = 0

        for question in questions {
            if questions.count > 1 {
                contentHeight += 16 // header
            }
            contentHeight += 20 // question text
            contentHeight += CGFloat(question.options.count) * 38 // option rows
        }

        // Inter-question spacing (only between questions, not after the last).
        contentHeight += CGFloat(max(0, questions.count - 1)) * 10

        let estimated = chromeHeight + contentHeight
        return min(Self.questionCardMaxHeight, max(Self.questionCardBaseHeight, estimated))
    }

    // MARK: - Event reposting

    /// Only a click on the panel's clear margin has to be passed on. One seen
    /// in another app, or in Settings, has already landed: posting it again
    /// clicked twice.
    nonisolated static func swallowedClick(inOwnWindow windowNumber: Int?, panelNumber: Int?) -> Bool {
        windowNumber != nil && windowNumber == panelNumber
    }

    /// What the app behind still has to get. With the button held only the
    /// press: the user's own drag and release follow it. A release from here
    /// ended every drag before it began, and a window's title bar beside the
    /// open notch could be clicked but never moved.
    nonisolated static func passedOn(isButtonDown: Bool) -> [CGEventType] {
        isButtonDown ? [.leftMouseDown] : [.leftMouseDown, .leftMouseUp]
    }

    private func repostMouseDown(at screenPoint: NSPoint) {
        let flippedY = NSScreen.screens.first.map { $0.frame.height - screenPoint.y } ?? screenPoint.y
        let events = Self.passedOn(isButtonDown: CGEventSource.buttonState(.combinedSessionState, button: .left))
        for (index, type) in events.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02 * Double(index)) {
                CGEvent(
                    mouseEventSource: nil, mouseType: type,
                    mouseCursorPosition: CGPoint(x: screenPoint.x, y: flippedY), mouseButton: .left
                )?.post(tap: .cghidEventTap)
            }
        }
    }
}

// MARK: - NotchPanel

private final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - NotchHostingView

final class NotchHostingView<Content: View>: NSHostingView<Content> {
    weak var notchController: OverlayPanelController?

    override var isOpaque: Bool {
        false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        // Ensure the panel is key before SwiftUI processes the click.
        // With nonactivatingPanel, hover-opened panels aren't key, so
        // SwiftUI Button may consume the first click for key acquisition
        // instead of firing its action.
        window?.makeKey()
        notchController?.panelBecameKeyByClick()
        super.mouseDown(with: event)
    }

    required init(rootView: Content) {
        super.init(rootView: rootView)
        // Concrete file URLs (Finder/desktop) AND file promises (Dock stacks,
        // browsers, Photos) — promise drags never carry .fileURL. Links and
        // text too, for the open Shelf; the closed notch takes only files.
        registerForDraggedTypes(FileShelfModule.droppedTypes)
        configureTransparency()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let controller = notchController,
              let model = controller.model else {
            return nil
        }

        guard let contentRect = controller.contentRect(for: model, in: bounds),
              contentRect.contains(point) else {
            return nil
        }

        return super.hitTest(point) ?? self
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDragOperation(for: sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDragOperation(for: sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        notchController?.openFileShelf?.dragEnded()
        notchController?.fileDragExited()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        notchController?.openFileShelf?.dragEnded()
        notchController?.fileDragEnded()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let shelf = notchController?.openFileShelf { return shelf.performDrop(sender) }
        return notchController?.acceptDrop(sender.draggingPasteboard) ?? false
    }

    private func fileDragOperation(for sender: any NSDraggingInfo) -> NSDragOperation {
        if let shelf = notchController?.openFileShelf { return shelf.dragUpdated(sender) }
        let urls = fileURLs(from: sender)
        let hasPromises = sender.draggingPasteboard.canReadObject(
            forClasses: [NSFilePromiseReceiver.self]
        )
        guard let notchController,
              notchController.updateFileDrag(
                screenLocation: screenLocation(for: sender),
                hasFileURLs: !urls.isEmpty || hasPromises
              ) else {
            return []
        }
        return .copy
    }

    private func fileURLs(from sender: any NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    private func screenLocation(for sender: any NSDraggingInfo) -> NSPoint {
        window?.convertPoint(toScreen: sender.draggingLocation) ?? sender.draggingLocation
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureTransparency()
    }

    private func configureTransparency() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func layout() {
        super.layout()
        // NSHostingView wraps content in internal NSScrollViews.
        // SwiftUI may recreate them when the view tree changes (e.g.
        // AutoHeightScrollView toggling between scroll/non-scroll mode),
        // so we must re-disable on every layout pass.
        // Guard: only modify properties when they differ to avoid
        // triggering additional layout passes that could loop.
        disableInternalScrollers(in: self)
    }

    private func disableInternalScrollers(in view: NSView) {
        if let scrollView = view as? NSScrollView {
            if scrollView.hasVerticalScroller { scrollView.hasVerticalScroller = false }
            if scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = false }
            if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
            return
        }
        for child in view.subviews {
            disableInternalScrollers(in: child)
        }
    }
}

// MARK: - NotchEventMonitors

@MainActor
final class NotchEventMonitors {
    private var globalMoveMonitor: Any?
    private var localMoveMonitor: Any?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var globalDragMonitor: Any?
    private var localDragMonitor: Any?
    private var globalDragEndMonitor: Any?
    private var localDragEndMonitor: Any?
    private var moveThrottle: PointerMoveThrottle?

    var isActive: Bool { globalMoveMonitor != nil }

    func start(
        mouseMoveHandler: @MainActor @escaping @Sendable (NSPoint) -> Void,
        mouseDownHandler: @MainActor @escaping @Sendable (NSPoint, Int?) -> Void,
        fileDragHandler: @MainActor @escaping @Sendable (NSPoint, Int, Int, Bool) -> Void,
        fileDragEndedHandler: @MainActor @escaping @Sendable () -> Void
    ) {
        let throttle = PointerMoveThrottle {
            let location = NSEvent.mouseLocation
            Task { @MainActor in mouseMoveHandler(location) }
        }
        moveThrottle = throttle
        nonisolated(unsafe) var dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount

        // Monitors run on the main thread.
        globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak throttle] _ in
            MainActor.assumeIsolated { throttle?.pointerMoved() }
        }

        localMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak throttle] event in
            MainActor.assumeIsolated { throttle?.pointerMoved() }
            return event
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { event in
            dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
            let location = NSEvent.mouseLocation
            Task { @MainActor in mouseDownHandler(location, nil) }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
            let location = NSEvent.mouseLocation
            let windowNumber = event.windowNumber
            Task { @MainActor in mouseDownHandler(location, windowNumber) }
            return event
        }

        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { _ in
            let pasteboard = NSPasteboard(name: .drag)
            let currentChangeCount = pasteboard.changeCount
            let mouseDownChangeCount = dragPasteboardChangeCountAtMouseDown
            let hasFileURLs = currentChangeCount != mouseDownChangeCount
                && pasteboard.canReadObject(
                    forClasses: [NSURL.self],
                    options: [.urlReadingFileURLsOnly: true]
                )
            let location = NSEvent.mouseLocation
            Task { @MainActor in
                fileDragHandler(location, mouseDownChangeCount, currentChangeCount, hasFileURLs)
            }
        }

        localDragMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { event in
            let pasteboard = NSPasteboard(name: .drag)
            let currentChangeCount = pasteboard.changeCount
            let mouseDownChangeCount = dragPasteboardChangeCountAtMouseDown
            let hasFileURLs = currentChangeCount != mouseDownChangeCount
                && pasteboard.canReadObject(
                    forClasses: [NSURL.self],
                    options: [.urlReadingFileURLsOnly: true]
                )
            let location = NSEvent.mouseLocation
            Task { @MainActor in
                fileDragHandler(location, mouseDownChangeCount, currentChangeCount, hasFileURLs)
            }
            return event
        }

        globalDragEndMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
            Task { @MainActor in fileDragEndedHandler() }
        }

        localDragEndMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            dragPasteboardChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
            Task { @MainActor in fileDragEndedHandler() }
            return event
        }
    }

    func stop() {
        if let m = globalMoveMonitor { NSEvent.removeMonitor(m) }
        if let m = localMoveMonitor { NSEvent.removeMonitor(m) }
        if let m = globalClickMonitor { NSEvent.removeMonitor(m) }
        if let m = localClickMonitor { NSEvent.removeMonitor(m) }
        if let m = globalDragMonitor { NSEvent.removeMonitor(m) }
        if let m = localDragMonitor { NSEvent.removeMonitor(m) }
        if let m = globalDragEndMonitor { NSEvent.removeMonitor(m) }
        if let m = localDragEndMonitor { NSEvent.removeMonitor(m) }
        globalMoveMonitor = nil
        localMoveMonitor = nil
        moveThrottle = nil
        globalClickMonitor = nil
        localClickMonitor = nil
        globalDragMonitor = nil
        localDragMonitor = nil
        globalDragEndMonitor = nil
        localDragEndMonitor = nil
    }
}

/// Passes on at most one pointer move every 50 ms, and always the last one:
/// a pointer that shot across the pill and stopped just past it was last seen
/// on it, so the notch opened (or stayed open) with nobody there.
@MainActor
final class PointerMoveThrottle {
    static let interval: TimeInterval = 0.05

    private let now: () -> TimeInterval
    private let after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private let deliver: @MainActor () -> Void
    private var lastDelivery = -TimeInterval.infinity
    private var isLastMoveWaiting = false

    init(
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        after: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, action in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(action) }
        },
        deliver: @escaping @MainActor () -> Void
    ) {
        self.now = now
        self.after = after
        self.deliver = deliver
    }

    func pointerMoved() {
        guard !isLastMoveWaiting else { return }
        let wait = lastDelivery + Self.interval - now()
        guard wait > 0 else {
            pass()
            return
        }
        isLastMoveWaiting = true
        after(wait) { [weak self] in
            self?.isLastMoveWaiting = false
            self?.pass()
        }
    }

    private func pass() {
        lastDelivery = now()
        deliver()
    }
}

// MARK: - NSScreen notch size helper

extension NSScreen {
    /// What CoreGraphics calls it; nil for one that's going away.
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// How the display the user picked for the notch is saved.
    var placementID: String { displayID.map { "display-\($0)" } ?? localizedName }

    var isNotchedScreen: Bool {
        safeAreaInsets.top > 0
            || auxiliaryTopLeftArea?.isEmpty == false
            || auxiliaryTopRightArea?.isEmpty == false
    }

    /// Simulated notch width used on non-notch (external) displays.
    /// Sized close to a real MacBook notch (~200pt) so the closed island
    /// doesn't feel disproportionately wide when the black rectangle is
    /// fully visible (not hidden behind a physical notch).
    static let externalDisplayNotchWidth: CGFloat = 190

    /// Floor for the closed pill on a non-notched display. A menu bar is
    /// never reported shorter than this in practice; it also guards the
    /// `topStatusBarHeight` fallback against a degenerate 0.
    static let minimumExternalClosedHeight: CGFloat = 22
    /// Compact density caps the external pill here even when the menu bar is
    /// taller (accessibility "large" menu bar), so the pill stays a slim strip
    /// at the top of the bar instead of filling it.
    static let compactExternalClosedHeightCap: CGFloat = 24

    /// Width of the physical cutout (or the simulated one on external
    /// displays). Height is the regular-density closed island height — see
    /// `closedIslandHeight(density:)`, the single source of truth for both the
    /// drawn pill and the pointer hit area.
    var notchSize: CGSize {
        CGSize(width: notchWidth, height: islandClosedHeight)
    }

    private var notchWidth: CGFloat {
        guard isNotchedScreen else {
            return Self.externalDisplayNotchWidth
        }

        // Authoritative: the auxiliary areas track the exact cutout at the
        // user's current scaled resolution, on every notched chassis.
        if let left = auxiliaryTopLeftArea?.width, left > 0,
           let right = auxiliaryTopRightArea?.width, right > 0 {
            return frame.width - left - right + 4
        }

        // Fallback: macOS reported a top safe-area inset without auxiliary
        // areas — estimate from the notched-chassis catalog instead of
        // degenerating to the full screen width.
        return NotchDisplayCatalog.estimatedNotchSize(forPointWidth: frame.width).width
    }

    var topStatusBarHeight: CGFloat {
        let reservedTopInset = max(0, frame.maxY - visibleFrame.maxY)
        if reservedTopInset > 0 {
            return reservedTopInset
        }

        if safeAreaInsets.top > 0 {
            return safeAreaInsets.top
        }

        return 24
    }

    /// Regular-density closed island height. Prefer
    /// `closedIslandHeight(density:)` wherever the active density is known.
    var islandClosedHeight: CGFloat {
        closedIslandHeight(density: .regular)
    }

    /// The closed island height for this screen — the ONE number the SwiftUI
    /// pill (`IslandPanelView.closedNotchHeight`) and the controller's
    /// `notchRect` / closed hit areas both read.
    func closedIslandHeight(density: IslandDensity) -> CGFloat {
        NSScreen.computeClosedIslandHeight(
            density: density,
            isNotched: isNotchedScreen,
            safeAreaInsetsTop: safeAreaInsets.top,
            catalogNotchHeight: isNotchedScreen
                ? NotchDisplayCatalog.estimatedNotchHeight(forPointSize: frame.size)
                : nil,
            menuBarHeight: topStatusBarHeight
        )
    }

    /// Tolerance before the catalog cutout height overrides the runtime safe
    /// area. A 1pt disagreement is rounding noise (and clamping it would open
    /// a visible seam under the notch); anything larger means the menu bar is
    /// standing taller than the physical cutout and the pill should not.
    static let notchCutoutClampTolerance: CGFloat = 1

    /// Pure helper so the height rule can be unit-tested without real screens.
    ///
    /// Notched displays: the runtime safe-area inset is authoritative for
    /// where the cutout ends, but it is clamped to the catalog cutout height
    /// (32pt Pro / 30pt Air at default scaling, scaled with the desktop width)
    /// whenever it exceeds it by more than `notchCutoutClampTolerance` — the
    /// pill must sit flush with the notch bottom, never below it. With no
    /// safe-area inset (auxiliary areas only) the catalog height is used.
    /// Both densities share this rule: a pill shorter than the cutout would
    /// expose the notch corners, so compact cannot go lower.
    ///
    /// Non-notched displays: the real menu-bar height (`topStatusBarHeight`,
    /// floor `minimumExternalClosedHeight`). Compact additionally caps at
    /// `compactExternalClosedHeightCap`. There is no phantom 38pt any more —
    /// the hit area matches the drawn pill.
    static func computeClosedIslandHeight(
        density: IslandDensity,
        isNotched: Bool,
        safeAreaInsetsTop: CGFloat,
        catalogNotchHeight: CGFloat?,
        menuBarHeight: CGFloat
    ) -> CGFloat {
        if isNotched {
            let cutout = (catalogNotchHeight ?? 0) > 0 ? catalogNotchHeight : nil
            guard safeAreaInsetsTop > 0 else {
                return cutout ?? max(menuBarHeight, minimumExternalClosedHeight)
            }
            guard let cutout else { return safeAreaInsetsTop }
            if safeAreaInsetsTop > cutout + notchCutoutClampTolerance {
                return cutout
            }
            return safeAreaInsetsTop
        }

        let menuBar = max(menuBarHeight, minimumExternalClosedHeight)
        switch density {
        case .regular:
            return menuBar
        case .compact:
            return min(menuBar, compactExternalClosedHeightCap)
        }
    }
}
