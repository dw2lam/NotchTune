import AppKit
import Testing
import NotchTuneCore
@testable import NotchTuneApp

/// On the main actor: the first use of a font on another thread, while the main
/// one sets up AppKit, can leave the two waiting for each other.
@MainActor
struct OverlayPanelControllerTests {
    @Test
    func aDamagedResetTimeShowsNoCountdown() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        func countdown(_ seconds: TimeInterval) -> String? {
            IslandPanelView.compactRemaining(until: now.addingTimeInterval(seconds), now: now)
        }
        #expect(countdown(4 * 3_600 + 43 * 60) == "4h43m")
        #expect(countdown(86_400 + 5 * 3_600) == "1d5h")
        #expect(countdown(20) == "1m")
        for seconds in [0, -5, 400 * 86_400, 1e300, .infinity, -.infinity, .nan] {
            #expect(countdown(seconds) == nil)
        }
    }

    @Test
    func missingSpacesListsDesktopsThePanelWasDroppedFrom() {
        #expect(CGSSpaceQuery.missingSpaces(windowSpaces: [1, 3], displaySpaces: [1, 2, 3, 4]) == [2, 4])
        #expect(CGSSpaceQuery.missingSpaces(windowSpaces: [1, 2, 3], displaySpaces: [1, 2, 3]).isEmpty)
        // Spaces on other displays don't count.
        #expect(CGSSpaceQuery.missingSpaces(windowSpaces: [1, 9], displaySpaces: [1]).isEmpty)
    }

    @Test
    func missingSpacesIsEmptyWhenTheWindowListIsUnknown() {
        // An SPI failure (or an ordered-out window) reports no Spaces: don't
        // treat that as "dropped from all of them".
        #expect(CGSSpaceQuery.missingSpaces(windowSpaces: [], displaySpaces: [1, 2]).isEmpty)
    }

    @Test
    func oneListOfSpacesAnswersBothFullscreenAndDesktops() {
        let displays: CGSSpaceQuery.DisplaySpaces = [
            ["Display Identifier": "A", "Current Space": ["type": 4], "Spaces": [["ManagedSpaceID": 1], ["ManagedSpaceID": 7]]],
            ["Display Identifier": "B", "Current Space": ["type": 0], "Spaces": [["ManagedSpaceID": 3]]],
        ]
        #expect(CGSSpaceQuery.currentSpaceType(on: "A", in: displays)?.isFullscreen == true)
        #expect(CGSSpaceQuery.currentSpaceType(on: "B", in: displays)?.isFullscreen == false)
        #expect(CGSSpaceQuery.spaceIDs(on: "A", in: displays) == [1, 7])
        #expect(CGSSpaceQuery.spaceIDs(on: "B", in: displays) == [3])
        // An unknown display among several, or no answer at all.
        #expect(CGSSpaceQuery.currentSpaceType(on: "C", in: displays) == nil)
        #expect(CGSSpaceQuery.spaceIDs(on: "C", in: displays).isEmpty)
        #expect(CGSSpaceQuery.currentSpaceType(on: "A", in: nil) == nil)
        #expect(CGSSpaceQuery.spaceIDs(on: "A", in: nil).isEmpty)
    }

    @Test
    func aDisplayThatIsGoneHasNoUUIDInsteadOfCrashing() {
        // Crashed 2.3.3 on a display change (keepPanelOffDesktops).
        #expect(FullscreenDisplayDetection.displayUUID(displayID: 0xDEAD_BEEF) == nil)
        #expect(FullscreenDisplayDetection.displayUUID(displayID: CGMainDisplayID()) != nil)
    }

    @Test
    func pillTextWidthsAreMeasuredOnceAndStayTheSame() {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        let direct = ceil(("Claude · refactor" as NSString).size(withAttributes: [.font: font]).width)
        #expect(IslandLiveActivity.textWidth("Claude · refactor", font: font) == direct)
        #expect(IslandLiveActivity.textWidth("Claude · refactor", font: font) == direct)
        // Same text in another font is its own entry.
        let other = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let otherDirect = ceil(("Claude · refactor" as NSString).size(withAttributes: [.font: other]).width)
        #expect(IslandLiveActivity.textWidth("Claude · refactor", font: other) == otherDirect)
    }

    @Test
    func thePrivateNotchLayerIsOffUnlessOptedIn() {
        // Shown, it takes the trackpad's desktop swipe from the Dock (#10).
        let key = NotchWindowLayer.defaultsKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }

        UserDefaults.standard.removeObject(forKey: key)
        #expect(NotchWindowLayer.isEnabled == false)
        UserDefaults.standard.set(true, forKey: key)
        #expect(NotchWindowLayer.isEnabled)
    }

    // MARK: - Pointer and clicks

    @Test
    func onlyAClickThePanelSwallowedIsPassedOn() {
        #expect(OverlayPanelController.swallowedClick(inOwnWindow: 7, panelNumber: 7))
        // Another app got it, or Settings did: again would be a double click.
        #expect(!OverlayPanelController.swallowedClick(inOwnWindow: nil, panelNumber: 7))
        #expect(!OverlayPanelController.swallowedClick(inOwnWindow: 8, panelNumber: 7))
        #expect(!OverlayPanelController.swallowedClick(inOwnWindow: nil, panelNumber: nil))
    }

    /// A release of its own ended a drag before it began, so a window beside
    /// the open notch could be clicked but not moved (issue #39).
    @Test
    func aPressPassedOnCanStillBecomeADrag() {
        #expect(OverlayPanelController.passedOn(isButtonDown: true) == [.leftMouseDown])
        #expect(OverlayPanelController.passedOn(isButtonDown: false) == [.leftMouseDown, .leftMouseUp])
    }

    @Test
    func hoverDeadlineChecksThePointerAgainBeforeTakingFocus() {
        let anchor = NSPoint(x: 100, y: 10)
        func valid(_ x: CGFloat, inside: Bool = true, buttons: Int = 0) -> Bool {
            OverlayPanelController.hoverStillValid(
                anchor: anchor, pointer: NSPoint(x: x, y: 10), inside: inside, buttons: buttons
            )
        }
        #expect(valid(103))
        #expect(!valid(103, inside: false))
        #expect(!valid(100, buttons: 1))
        #expect(!valid(140))
    }

    @Test
    func theLastPointerMoveIsAlwaysPassedOn() {
        var now: TimeInterval = 100
        var waiting: [(delay: TimeInterval, action: @MainActor () -> Void)] = []
        var delivered: [TimeInterval] = []
        let throttle = PointerMoveThrottle(
            now: { now },
            after: { waiting.append(($0, $1)) },
            deliver: { delivered.append(now) }
        )

        throttle.pointerMoved()
        #expect(delivered == [100])
        // On the pill at 100.00, already past it at 100.01 and still there.
        now = 100.01
        throttle.pointerMoved()
        now = 100.02
        throttle.pointerMoved()
        #expect(delivered == [100])
        #expect(waiting.count == 1)
        now = 100 + waiting[0].delay + 0.01
        waiting.removeFirst().action()
        #expect(delivered.count == 2)
        #expect(waiting.isEmpty)

        now += PointerMoveThrottle.interval
        throttle.pointerMoved()
        #expect(delivered.count == 3)
    }

    @Test
    func aNotchOpenedByHandStaysOnItsDisplay() {
        for reason in [NotchOpenReason.hover, .click, .drag] {
            #expect(OverlayPanelController.staysOnItsDisplay(openedBy: reason))
        }
        for reason in [NotchOpenReason.notification, .boot, nil] {
            #expect(!OverlayPanelController.staysOnItsDisplay(openedBy: reason))
        }
    }

    @Test
    func closedSurfaceRectCentersOnNotch() {
        let notchRect = NSRect(x: 200, y: 900, width: 200, height: 38)
        let closedWidth: CGFloat = 320

        let rect = OverlayPanelController.closedSurfaceRect(
            notchRect: notchRect,
            closedWidth: closedWidth
        )

        // Centered on notch midX (300), width 320
        #expect(rect.minX == 140)
        #expect(rect.minY == 900)
        #expect(rect.width == 320)
        #expect(rect.height == 38)
    }

    @Test
    func closedSurfaceRectHitTestingBoundary() {
        let notchRect = NSRect(x: 400, y: 1_000, width: 200, height: 38)
        let closedWidth: CGFloat = 420

        let rect = OverlayPanelController.closedSurfaceRect(
            notchRect: notchRect,
            closedWidth: closedWidth
        )

        #expect(rect.contains(NSPoint(x: rect.minX + 2, y: rect.midY)))
        #expect(rect.contains(NSPoint(x: rect.maxX - 2, y: rect.midY)))
        #expect(!rect.contains(NSPoint(x: rect.minX - 1, y: rect.midY)))
        #expect(!rect.contains(NSPoint(x: rect.maxX + 1, y: rect.midY)))
    }

    @Test
    func edgeInclusiveHitTestingTreatsMaxBoundaryAsInside() {
        let rect = NSRect(x: 100, y: 200, width: 224, height: 8)
        #expect(OverlayPanelController.rectContainsIncludingEdges(rect, point: NSPoint(x: 150, y: 208)))
        #expect(OverlayPanelController.rectContainsIncludingEdges(rect, point: NSPoint(x: 324, y: 205)))
        #expect(!OverlayPanelController.rectContainsIncludingEdges(rect, point: NSPoint(x: 325, y: 205)))
        #expect(!OverlayPanelController.rectContainsIncludingEdges(rect, point: NSPoint(x: 150, y: 209)))
    }

    @Test
    func notchedDisplayClosedWidthWrapsPhysicalNotchWithFixedReserve() {
        // v6 MacBook layout: outer width = wing + physical notch + wing.
        // The wing is large enough to keep the right-side tile grid outside the notch cutout.
        let width = OverlayPanelController.closedPanelWidth(
            notchWidth: 224,
            isNotchedDisplay: true
        )
        #expect(width == CGFloat(224 + (IslandChromeMetrics.regular.notchedClosedWingReserve() * 2)))
    }

    @Test
    func notchedWingReserveGrowsForDenseAgentTiles() {
        let reserve = IslandChromeMetrics.regular.notchedClosedWingReserve(rightSlotWidth: 38)
        #expect(reserve > IslandChromeMetrics.regular.notchedClosedMinimumWingReserve)
        #expect(reserve == 60)
    }

    @Test
    func externalDisplayClosedWidthUsesFixedHitArea() {
        // v6 external layout: fluid in SwiftUI, but the controller uses a
        // generous fixed hit-area so hover/click works without knowing the
        // live content width.
        let width = OverlayPanelController.closedPanelWidth(
            notchWidth: 0,
            isNotchedDisplay: false
        )
        #expect(width == CGFloat(360))
    }

    @Test
    func clickOpensActivateThePanel() {
        #expect(OverlayPanelController.shouldActivatePanel(for: .click))
    }

    @Test
    func passiveOpensDoNotActivateThePanel() {
        #expect(!OverlayPanelController.shouldActivatePanel(for: .hover))
        #expect(!OverlayPanelController.shouldActivatePanel(for: .drag))
        #expect(!OverlayPanelController.shouldActivatePanel(for: .notification))
        #expect(!OverlayPanelController.shouldActivatePanel(for: .boot))
        #expect(!OverlayPanelController.shouldActivatePanel(for: nil))
    }

    @Test
    func onlyAHoverOpenTakesTheKeyboardAtOnce() {
        #expect(OverlayPanelController.takesKeyOnOpen(for: .hover))
        #expect(!OverlayPanelController.takesKeyOnOpen(for: .notification))
        #expect(!OverlayPanelController.takesKeyOnOpen(for: .boot))
        #expect(!OverlayPanelController.takesKeyOnOpen(for: .drag))
        #expect(!OverlayPanelController.takesKeyOnOpen(for: nil))
    }

    @Test
    func aCloseHoldsResizesButNeverADisplayMove() {
        let current = NSRect(x: 100, y: 500, width: 640, height: 400)
        let shorter = NSRect(x: 100, y: 600, width: 640, height: 300)
        let narrower = NSRect(x: 160, y: 700, width: 520, height: 200)
        let otherDisplay = NSRect(x: 2100, y: 500, width: 640, height: 400)

        #expect(OverlayPanelController.isSameDisplayPlacement(current, shorter))
        #expect(OverlayPanelController.isSameDisplayPlacement(current, narrower))
        #expect(!OverlayPanelController.isSameDisplayPlacement(current, otherDisplay))
    }

    @Test
    func aClosingWindowWidensForThePillButKeepsItsHeight() {
        // A notification card's window closing onto the wider resting one.
        let card = NSRect(x: 460, y: 700, width: 520, height: 200)
        let resting = NSRect(x: 400, y: 500, width: 640, height: 400)
        let held = OverlayPanelController.heldCloseFrame(current: card, target: resting)
        #expect(held == NSRect(x: 400, y: 700, width: 640, height: 200))

        // Never narrower than it already is.
        let wide = NSRect(x: 400, y: 500, width: 640, height: 400)
        let narrow = NSRect(x: 460, y: 700, width: 520, height: 200)
        #expect(OverlayPanelController.heldCloseFrame(current: wide, target: narrow) == wide)
    }

    private func pointerKeyFocus(
        isOpened: Bool = true,
        pointerOnPanel: Bool,
        isKey: Bool,
        pointerMadeKey: Bool = false,
        isEditingText: Bool = false
    ) -> OverlayPanelController.PointerKeyFocus {
        OverlayPanelController.pointerKeyFocus(
            isOpened: isOpened,
            pointerOnPanel: pointerOnPanel,
            isKey: isKey,
            pointerMadeKey: pointerMadeKey,
            isEditingText: isEditingText
        )
    }

    @Test
    func thePointerOnTheOpenNotchGivesItTheKeyboard() {
        #expect(pointerKeyFocus(pointerOnPanel: true, isKey: false) == .take)
        #expect(pointerKeyFocus(pointerOnPanel: true, isKey: true, pointerMadeKey: true) == .keep)
        // A closed pill under the pointer never takes it.
        #expect(pointerKeyFocus(isOpened: false, pointerOnPanel: true, isKey: false) == .keep)
    }

    @Test
    func thePointerLeavingHandsTheKeyboardBack() {
        #expect(pointerKeyFocus(pointerOnPanel: false, isKey: true, pointerMadeKey: true) == .handBack)
        #expect(pointerKeyFocus(isOpened: false, pointerOnPanel: false, isKey: true, pointerMadeKey: true) == .handBack)
    }

    @Test
    func focusFromAClickOrAFieldBeingTypedInStays() {
        #expect(pointerKeyFocus(pointerOnPanel: false, isKey: true, pointerMadeKey: false) == .keep)
        #expect(pointerKeyFocus(pointerOnPanel: false, isKey: true, pointerMadeKey: true, isEditingText: true) == .keep)
        #expect(pointerKeyFocus(pointerOnPanel: false, isKey: false, pointerMadeKey: true) == .keep)
    }

    @Test
    func fileDragTargetRequiresFilesInsideTheNativeDropZone() {
        let activationRect = NSRect(x: 400, y: 900, width: 320, height: 60)
        let retentionRect = NSRect(x: 300, y: 856, width: 520, height: 104)

        #expect(!OverlayPanelController.shouldPresentFileDragTarget(
            hasFileURLs: false,
            screenLocation: NSPoint(x: 500, y: 920),
            activationRect: activationRect,
            retentionRect: retentionRect,
            isAlreadyPresenting: false
        ))
        #expect(OverlayPanelController.shouldPresentFileDragTarget(
            hasFileURLs: true,
            screenLocation: NSPoint(x: 500, y: 920),
            activationRect: activationRect,
            retentionRect: retentionRect,
            isAlreadyPresenting: false
        ))
        #expect(!OverlayPanelController.shouldPresentFileDragTarget(
            hasFileURLs: true,
            screenLocation: NSPoint(x: 350, y: 870),
            activationRect: activationRect,
            retentionRect: retentionRect,
            isAlreadyPresenting: false
        ))
        #expect(OverlayPanelController.shouldPresentFileDragTarget(
            hasFileURLs: true,
            screenLocation: NSPoint(x: 350, y: 870),
            activationRect: activationRect,
            retentionRect: retentionRect,
            isAlreadyPresenting: true
        ))
    }

    @Test
    func aDragFarAwayOnlyNeedsCheckingToClearAnExistingTarget() {
        let rect = NSRect(x: 400, y: 900, width: 320, height: 38)
        let far = NSPoint(x: 500, y: 100)
        #expect(!OverlayPanelController.needsDragCheck(at: far, closedRect: rect, tracking: false))
        #expect(OverlayPanelController.needsDragCheck(at: far, closedRect: rect, tracking: true))
        #expect(OverlayPanelController.needsDragCheck(at: NSPoint(x: 405, y: 860), closedRect: rect, tracking: false))
    }

    @Test
    func anUnchangedDragBoardNeverProbesItsContents() {
        var probes = 0
        func probe() -> Bool { probes += 1; return true }
        for _ in 0..<1000 {
            _ = OverlayPanelController.shouldWakePanelForFileDrag(
                pasteboardChangeCountAtMouseDown: 41, currentPasteboardChangeCount: 41, hasFileURLs: probe()
            )
        }
        #expect(probes == 0)
    }

    @Test
    func closedNotchOnlyWakesForAFreshFileDragPasteboard() {
        #expect(!OverlayPanelController.shouldWakePanelForFileDrag(
            pasteboardChangeCountAtMouseDown: 41,
            currentPasteboardChangeCount: 41,
            hasFileURLs: true
        ))
        #expect(!OverlayPanelController.shouldWakePanelForFileDrag(
            pasteboardChangeCountAtMouseDown: 41,
            currentPasteboardChangeCount: 42,
            hasFileURLs: false
        ))
        #expect(OverlayPanelController.shouldWakePanelForFileDrag(
            pasteboardChangeCountAtMouseDown: 41,
            currentPasteboardChangeCount: 42,
            hasFileURLs: true
        ))
    }

    @Test
    func fileDragActivationAreaHugsTheClosedNotch() {
        let closedRect = NSRect(x: 400, y: 900, width: 320, height: 38)
        let activationRect = OverlayPanelController.fileDragActivationRect(
            closedSurfaceRect: closedRect
        )

        // Tight hit zone: only edge tolerance, no approach padding — the
        // approach zone hints instead of opening.
        #expect(activationRect == NSRect(x: 394, y: 896, width: 332, height: 46))
        #expect(activationRect.contains(NSPoint(x: closedRect.midX, y: closedRect.minY - 3)))
        #expect(!activationRect.contains(NSPoint(x: closedRect.midX, y: closedRect.minY - 8)))
    }

    @Test
    func fileDragHintAreaSurroundsTheActivationArea() {
        let closedRect = NSRect(x: 400, y: 900, width: 320, height: 38)
        let hintRect = OverlayPanelController.fileDragHintRect(
            closedSurfaceRect: closedRect
        )
        let activationRect = OverlayPanelController.fileDragActivationRect(
            closedSurfaceRect: closedRect
        )

        #expect(hintRect == NSRect(x: 304, y: 836, width: 512, height: 166))
        #expect(hintRect.contains(activationRect))
        // Approaching from below / the side hints without activating.
        let approach = NSPoint(x: closedRect.midX - 80, y: closedRect.minY - 40)
        #expect(hintRect.contains(approach))
        #expect(!activationRect.contains(approach))
    }

    @Test
    func activeFileDragRetentionCoversTheStripAndTheDropBox() {
        let notchRect = NSRect(x: 500, y: 962, width: 224, height: 38)
        let retentionRect = OverlayPanelController.fileDragRetentionRect(
            notchRect: notchRect,
            openedWidth: 520
        )

        // 38pt closed strip + the 104pt drop box below it.
        #expect(retentionRect == NSRect(x: 352, y: 858, width: 520, height: 142))
    }

    /// Regression: the drop box was drawn ~200pt tall under the strip while
    /// the retention area stopped 104pt below the top edge, so dragging onto
    /// the box's "Throw anything in" label closed it before the drop.
    @Test @MainActor
    func theWholeDrawnDropBoxKeepsAFileDragOpen() throws {
        let screen = try #require(NSScreen.screens.first)
        let model = AppModel()
        let controller = OverlayPanelController()
        controller.model = model
        model.notchStatus = .opened
        model.notchOpenReason = .drag

        let closedHeight = screen.closedIslandHeight(density: model.islandDensity)
        let size = controller.openedPanelSizeForTests(on: screen)
        // The opened surface SwiftUI draws: the window minus its shadow inset.
        let drawnHeight = size.height - IslandChromeMetrics.openedShadowBottomInset
        let openedWidth = controller.openedPanelWidth(for: screen)
        let top = screen.frame.maxY
        let notchRect = NSRect(
            x: screen.frame.midX - 100, y: top - closedHeight,
            width: 200, height: closedHeight
        )
        let retention = OverlayPanelController.fileDragRetentionRect(
            notchRect: notchRect,
            openedWidth: openedWidth
        )

        // The box's centre (where its label sits) and its bottom edge both
        // keep the target open.
        let boxCentre = NSPoint(x: screen.frame.midX, y: top - closedHeight - (drawnHeight - closedHeight) / 2)
        let boxBottom = NSPoint(x: screen.frame.midX, y: top - drawnHeight)
        #expect(OverlayPanelController.rectContainsIncludingEdges(retention, point: boxCentre))
        #expect(OverlayPanelController.rectContainsIncludingEdges(retention, point: boxBottom))
        // …and the box is the designed size, not stretched to the 200pt floor.
        #expect(drawnHeight == closedHeight + 104)
    }

    @Test
    func islandTabsHaveAFullCapsuleSizedHitTarget() {
        #expect(IslandPanelView.tabHitTargetHeight >= 30)
    }

    @Test
    func openedNotchHeaderFitsClaudeAndCodexOutsidePhysicalNotch() {
        let totalWidth = OverlayPanelController.preferredNotchOpenedPanelWidth
        let physicalNotchWidth: CGFloat = 224
        let horizontalPadding: CGFloat = 16
        let safetyInset: CGFloat = 12
        let controlSpacing: CGFloat = 8
        let contentWidth = totalWidth - (horizontalPadding * 2)
        let rawWingWidth = ((totalWidth - physicalNotchWidth) / 2) - horizontalPadding
        let buttonStripWidth = IslandPanelView.headerControlStripWidth(
            controlCount: 2,
            buttonSize: 22,
            spacing: controlSpacing
        )

        let metrics = IslandPanelView.calculateOpenedHeaderMetrics(
            contentWidth: contentWidth,
            rawLeftWidth: rawWingWidth,
            rawRightWidth: rawWingWidth,
            laneSafetyInset: safetyInset,
            headerButtonsWidth: buttonStripWidth,
            controlSpacing: controlSpacing,
            minimumRightUsageLaneWidth: 58
        )

        #expect(totalWidth == 620)
        #expect(buttonStripWidth == 52)
        #expect(metrics.leftUsageWidth == 170)
        #expect(metrics.rightUsageWidth == 110)
        #expect(metrics.centerGapWidth == physicalNotchWidth + (safetyInset * 2))
    }

    /// A notch whose Shelf takes files, as after a real launch.
    @MainActor
    private func withFileDrops(_ body: (AppModel, OverlayPanelController, FileShelfModule, ShelfRig) async throws -> Void) async throws {
        try await withShelfRig { rig in
            let shelf = FileShelfModule(context: rig.context, services: rig.services, thumbnailer: { _ in nil }, discard: { _ in })
            let model = AppModel()
            model.tools = ToolHost(defaults: rig.defaults, permissions: rig.context.permissions) { _ in [shelf] }
            model.tools.activate(model: model)
            defer { model.tools.shutdown() }
            await shelf.waitUntilLoaded()
            // No saved state has the Shelf off.
            let hidden = model.islandHiddenTabs
            model.islandHiddenTabs = []
            defer { model.islandHiddenTabs = hidden }
            let controller = OverlayPanelController()
            controller.model = model
            try await body(model, controller, shelf, rig)
        }
    }

    @Test @MainActor
    func aFileDragThatLeavesPutsTheNotchBackAsItWas() async throws {
        try await withFileDrops { model, controller, shelf, rig in
            let file = try rig.file("a.txt")
            rig.pasteboard.clearContents()
            rig.pasteboard.writeObjects([file as NSURL])

            model.islandActiveTab = .gadgets
            model.notchOpen(reason: .click)
            #expect(!controller.acceptDrop(rig.pasteboard))
            controller.presentFileDragTarget()
            #expect(model.notchOpenReason == .drag && model.islandActiveTab == .gadgets)
            controller.restoreStateBeforeFileDrag()
            #expect(model.notchStatus == .opened && model.notchOpenReason == .click && model.islandActiveTab == .gadgets)

            model.notchStatus = .closed
            model.notchOpenReason = nil
            controller.presentFileDragTarget()
            #expect(model.notchStatus == .opened)
            controller.restoreStateBeforeFileDrag()
            #expect(model.notchStatus == .closed && model.notchOpenReason == nil && model.islandActiveTab == .gadgets)
            #expect(shelf.items.isEmpty)
        }
    }

    @Test @MainActor
    func aFileDroppedOnTheClosedNotchLandsOnTheShelf() async throws {
        try await withFileDrops { model, controller, shelf, rig in
            let file = try rig.file("a.txt")
            rig.pasteboard.clearContents()
            rig.pasteboard.writeObjects([file as NSURL])
            model.islandActiveTab = .agents
            model.notchStatus = .closed
            model.notchOpenReason = nil

            controller.presentFileDragTarget()
            #expect(controller.acceptDrop(rig.pasteboard))
            #expect(shelf.items.map(\.title) == ["a.txt"])
            #expect(model.islandActiveTab == .shelf && model.notchStatus == .opened && model.notchOpenReason == .click)
            // Leaving afterwards doesn't undo it.
            controller.restoreStateBeforeFileDrag()
            #expect(model.notchStatus == .opened && model.islandActiveTab == .shelf)
            // Dropped again: still one, and the tour sees it.
            let last = OnboardingTourController.context(of: model)
            #expect(last.activeTab == .shelf)

            model.islandHiddenTabs.insert(.shelf)
            #expect(controller.fileShelf == nil)
        }
    }

    @Test @MainActor
    func longAgentsListNeverGrowsThePanelPastTheScreen() throws {
        let screen = try #require(NSScreen.screens.first)
        let model = AppModel()
        let controller = OverlayPanelController()
        controller.model = model
        var session = AgentSession(
            id: "s", title: "Codex · s", tool: .codex, origin: .live,
            attachmentState: .attached, phase: .running, summary: "Running", updatedAt: .now
        )
        session.isProcessAlive = true
        model.state = SessionState(sessions: [session])
        model.islandActiveTab = .agents
        model.notchStatus = .opened
        model.notchOpenReason = .click
        // Forty sessions' worth of rows, as SwiftUI would measure them.
        model.measuredAgentsContentHeight = 40 * 64

        let size = controller.openedPanelSizeForTests(on: screen)
        #expect(size.height <= screen.frame.maxY - screen.visibleFrame.minY)

        // A short list keeps its natural height.
        model.measuredAgentsContentHeight = 120
        #expect(controller.openedPanelSizeForTests(on: screen).height < size.height)
    }

    @Test @MainActor
    func openedContentBudgetLeavesRoomBelowAndKeepsTheEmptyStateFloor() {
        let budget = OverlayPanelController.maxOpenedContentHeight(
            availableHeight: 1_100, closedHeight: 32, bottomInset: 24
        )
        #expect(budget < 1_100 - 32 - 24)
        #expect(budget > 900)
        #expect(OverlayPanelController.maxOpenedContentHeight(
            availableHeight: 150, closedHeight: 32, bottomInset: 24
        ) == 200)
    }

    // MARK: - closedIslandHeight (single source of truth for the closed pill)

    @Test
    func notchedHeightTrustsSafeAreaWhenItMatchesTheCutout() {
        // 14" Pro at default scaling: safe area 32, catalog 32.
        let height = NSScreen.computeClosedIslandHeight(
            density: .regular,
            isNotched: true,
            safeAreaInsetsTop: 32,
            catalogNotchHeight: 32,
            menuBarHeight: 32
        )
        #expect(height == 32)
    }

    @Test
    func notchedHeightClampsToTheCatalogCutoutWhenTheMenuBarStandsTaller() {
        // Enlarged menu bar reports a 37pt safe area over a 32pt cutout: the
        // pill must not stand below the physical notch.
        for density in IslandDensity.allCases {
            let height = NSScreen.computeClosedIslandHeight(
                density: density,
                isNotched: true,
                safeAreaInsetsTop: 37,
                catalogNotchHeight: 32,
                menuBarHeight: 37
            )
            #expect(height == 32)
        }
    }

    @Test
    func notchedHeightToleratesOnePointOfCatalogRounding() {
        // A 1pt disagreement is rounding noise; clamping it would open a seam.
        let height = NSScreen.computeClosedIslandHeight(
            density: .compact,
            isNotched: true,
            safeAreaInsetsTop: 33,
            catalogNotchHeight: 32,
            menuBarHeight: 33
        )
        #expect(height == 33)
    }

    @Test
    func notchedHeightNeverGoesBelowTheSafeAreaWhenTheCatalogIsTaller() {
        // Auto-hide menu bar / smaller runtime inset than the catalog: keep
        // the runtime value (matches the old "no visible gap" rule).
        let height = NSScreen.computeClosedIslandHeight(
            density: .regular,
            isNotched: true,
            safeAreaInsetsTop: 34,
            catalogNotchHeight: 37,
            menuBarHeight: 37
        )
        #expect(height == 34)
    }

    @Test
    func notchedHeightFallsBackToTheCatalogWithoutASafeArea() {
        // Auxiliary areas only (no safe-area inset reported).
        let height = NSScreen.computeClosedIslandHeight(
            density: .regular,
            isNotched: true,
            safeAreaInsetsTop: 0,
            catalogNotchHeight: 38,
            menuBarHeight: 24
        )
        #expect(height == 38)
    }

    @Test
    func externalHeightIsTheRealMenuBarNotThePhantom38() {
        let regular = NSScreen.computeClosedIslandHeight(
            density: .regular,
            isNotched: false,
            safeAreaInsetsTop: 0,
            catalogNotchHeight: nil,
            menuBarHeight: 24
        )
        #expect(regular == 24)

        let large = NSScreen.computeClosedIslandHeight(
            density: .regular,
            isNotched: false,
            safeAreaInsetsTop: 0,
            catalogNotchHeight: nil,
            menuBarHeight: 30
        )
        #expect(large == 30)
    }

    @Test
    func externalCompactHeightCapsAt24AndFloorsAt22() {
        let usual = NSScreen.computeClosedIslandHeight(
            density: .compact,
            isNotched: false,
            safeAreaInsetsTop: 0,
            catalogNotchHeight: nil,
            menuBarHeight: 24
        )
        #expect(usual == 24)

        let large = NSScreen.computeClosedIslandHeight(
            density: .compact,
            isNotched: false,
            safeAreaInsetsTop: 0,
            catalogNotchHeight: nil,
            menuBarHeight: 30
        )
        #expect(large == 24)

        let degenerate = NSScreen.computeClosedIslandHeight(
            density: .compact,
            isNotched: false,
            safeAreaInsetsTop: 0,
            catalogNotchHeight: nil,
            menuBarHeight: 0
        )
        #expect(degenerate == 22)
    }

    @Test
    func closedHitAreaWidthFollowsTheDensityMetrics() {
        let regular = OverlayPanelController.closedPanelWidth(
            notchWidth: 224,
            isNotchedDisplay: true,
            metrics: .regular
        )
        let compact = OverlayPanelController.closedPanelWidth(
            notchWidth: 224,
            isNotchedDisplay: true,
            metrics: .compact
        )
        // Regular: glyph 24 + padding 14 + gap 8 = 46 (> the 44 floor).
        // Compact: 18 + 10 + 6 = 34 → the 36 floor wins.
        #expect(regular == CGFloat(224 + 46 * 2))
        #expect(compact == CGFloat(224 + 36 * 2))
        #expect(compact < regular)
    }
}
