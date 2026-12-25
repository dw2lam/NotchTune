import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The one edit mode: how it starts, steps back and ends, the room each page
/// gets, and the features' cards being moved and taken away with a mouse.
/// Set `NOTCHTUNE_PANEL_RENDER_DIR` to also write pictures of every page.
@MainActor
@Suite(.serialized)
struct NotchEditorTests {
    @Test
    func editingNeedsTheOpenNotchAndEndsWhenAnAgentAsks() {
        let (model, _) = NotchLibraryTests.model()
        model.notchStatus = .closed
        model.beginEditingNotch()
        model.openNotchLibrary()
        #expect(!model.isEditingNotch && model.overlay.library == nil)

        model.notchStatus = .opened
        model.openNotchLibrary()
        #expect(model.isEditingNotch && model.overlay.library != nil)
        #expect(!model.overlay.shouldAutoCollapseOnMouseLeave)
        // An approval takes the panel over, library or not.
        model.notchOpenReason = .notification
        #expect(!model.isEditingNotch && model.overlay.library == nil)
        #expect(model.overlay.editorPage == .cards)

        model.notchOpenReason = .click
        model.beginEditingNotch()
        model.notchStatus = .closed
        #expect(!model.isEditingNotch)
    }

    @Test
    func escapeStepsBackOneThingAtATime() {
        let (model, _) = NotchLibraryTests.model(on: .system)
        model.openNotchLibrary()
        model.overlay.library?.query = "cpu"
        model.stepBackInNotchEditor()
        #expect(model.overlay.library?.query == "")
        model.stepBackInNotchEditor()
        #expect(model.isArrangingNotch && model.overlay.library == nil)
        model.overlay.editorPage = .tune(.cpu)
        model.stepBackInNotchEditor()
        #expect(model.isArrangingNotch)
        model.stepBackInNotchEditor()
        #expect(!model.isEditingNotch)
        model.notchStatus = .closed
    }

    @Test
    func anotherTabLeavesAWidgetsOptions() {
        let (model, _) = NotchLibraryTests.model(on: .system)
        model.beginEditingNotch()
        model.overlay.editorPage = .tune(.cpu)
        model.selectTabWhileEditing(.tools)
        #expect(model.isArrangingNotch && model.islandActiveTab == .tools)
        // Mirror has nothing to add: back to its (empty) page.
        model.openNotchLibrary()
        model.selectTabWhileEditing(.mirror)
        #expect(model.isArrangingNotch)
        model.notchStatus = .closed
    }

    @Test
    func theLibraryHasItsOwnHeight() throws {
        let (model, _) = NotchLibraryTests.model(on: .music)
        let screen = try #require(NSScreen.screens.first)
        let controller = OverlayPanelController()
        controller.model = model
        func height() -> CGFloat { controller.openedPanelSizeForTests(on: screen).height }
        let music = height()
        model.openNotchLibrary()
        let library = height()
        model.selectTabWhileEditing(.gadgets)
        #expect(height() == library, "whatever the tab behind it")
        model.selectTabWhileEditing(.music)
        model.toggleNotchLibrary()
        #expect(height() == music)
        model.notchStatus = .closed
    }

    // MARK: Cards

    @Test
    func cardsKeepTheOrderTheyWerePutIn() {
        let (model, defaults) = NotchLibraryTests.model()
        let store = model.tools.store
        store.setCardOrder([.keepAwake, .timers])
        store.setCardOrder([.snippets, .fileShelf])
        #expect(store.arranged([.timers, .keepAwake, .quickToggles]) == [.keepAwake, .timers, .quickToggles])
        let again = ToolFeatureStore(defaults: defaults)
        #expect(again.cardOrder == store.cardOrder)
        #expect(again.arranged([.fileShelf, .clipboardHistory, .snippets]) == [.snippets, .fileShelf, .clipboardHistory])
    }

    /// From Settings, where the features that are off have places too.
    @Test
    func aCardTakesAnothersPlaceAmongItsOwnTabs() {
        let (model, defaults) = NotchLibraryTests.model()
        let store = model.tools.store
        store.setCardOrder([.snippets, .fileShelf])
        store.moveCard(.displays, toPlaceOf: .timers)
        let tools = ToolFeatureID.allCases.filter { $0.home == .tools }
        #expect(store.arranged(tools) == [.displays] + tools.filter { $0 != .displays })
        store.moveCard(.displays, toPlaceOf: .keepAwake)
        #expect(store.arranged(tools).prefix(3) == [.timers, .keepAwake, .displays])
        // Not onto another tab, and that one keeps its order.
        store.moveCard(.displays, toPlaceOf: .notes)
        #expect(store.arranged(tools).prefix(3) == [.timers, .keepAwake, .displays])
        #expect(ToolFeatureStore(defaults: defaults).arranged([.fileShelf, .snippets]) == [.snippets, .fileShelf])
    }

    @Test
    func aTallCardAndAShortOneDoNotTradePlacesBackAndForth() {
        // The tall one (200) held where the short one (40) was: its place
        // depends only on where it's held.
        let others: [CGFloat] = [40, 40]
        #expect(EditableToolCards.slot(top: 0, others: others, spacing: 10) == 0)
        #expect(EditableToolCards.slot(top: 24, others: others, spacing: 10) == 0)
        #expect(EditableToolCards.slot(top: 26, others: others, spacing: 10) == 1)
        #expect(EditableToolCards.slot(top: 400, others: others, spacing: 10) == 2)
    }

    private final class Card: ToolModule {
        let id: ToolFeatureID
        let height: CGFloat
        init(_ id: ToolFeatureID, height: CGFloat) { (self.id, self.height) = (id, height) }
        func start() {}
        func stop() {}
        func notchSection(isLive: Bool) -> AnyView? {
            AnyView(RoundedRectangle(cornerRadius: 12).fill(.gray).frame(height: height))
        }
    }

    @Test
    func holdDragAndMinusWorkOnTheFeaturesCards() async throws {
        try await OffscreenGestureLock.shared.run {
            let (model, defaults) = NotchLibraryTests.model()
            model.tools = ToolHost(defaults: defaults) { _ in
                [Card(.timers, height: 60), Card(.keepAwake, height: 120)]
            }
            for id in [ToolFeatureID.timers, .keepAwake] { model.tools.store.setEnabled(id, true) }
            let size = CGSize(width: 620, height: 420)
            let window = Self.window(Host(model: model), size: size)
            defer { window.orderOut(nil) }
            await settle(seconds: 0.2)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: size.height - y) }

            // Held, then dragged under the taller one, in one press.
            var at = point(300, 30)
            Self.send(.leftMouseDown, at: at, in: window)
            await settle(seconds: HoldToEdit.duration + 0.3)
            #expect(model.isArrangingNotch)
            while at.y > point(0, 170).y {
                at.y -= 10
                Self.send(.leftMouseDragged, at: at, in: window)
                await settle(seconds: 0.012)
            }
            Self.send(.leftMouseUp, at: at, in: window)
            await settle(seconds: 0.4)
            let home = ToolFeatureID.timers.home
            #expect(model.tools.enabledModules(in: home).map(\.id) == [.keepAwake, .timers])

            // The first card's minus.
            await Self.click(point(17, 3), in: window)
            await settle(seconds: 0.4)
            #expect(!model.tools.store.isEnabled(.keepAwake))
            #expect(model.isArrangingNotch)

            // The dashed slot under what's left opens the library.
            await Self.click(point(300, 2 + 60 + 10 + 20), in: window)
            #expect(model.overlay.library != nil)
            model.notchStatus = .closed
        }
    }

    /// The library as it's used: a card beside the middle rolls in when it's
    /// clicked, the one in the middle is added, typing rolls to the match.
    @Test
    func clickingAndTypingInTheLibrary() async throws {
        try await OffscreenGestureLock.shared.run {
            let (model, _) = NotchLibraryTests.model(on: .shelf)
            model.openNotchLibrary()
            let library = try #require(model.overlay.library)
            let size = CGSize(width: 620, height: NotchLibraryView.height)
            let window = Self.window(NotchLibraryView(model: model, library: library), size: size)
            defer { window.orderOut(nil) }
            await settle(seconds: 0.4)
            let start = library.wheel.centered
            let first = try #require(library.centered)
            let cards = size.height - (2 + 30 + 10 + NotchLibraryView.cardSize.height / 2)
            await Self.click(CGPoint(x: 310 + 170, y: cards), in: window)
            await settle(seconds: 0.6)
            #expect(await settles { !library.wheel.isMoving })
            #expect(library.wheel.centered == start + 1)
            await Self.click(CGPoint(x: 310 - 170, y: cards), in: window)
            await settle(seconds: 0.6)
            #expect(await settles { !library.wheel.isMoving })
            #expect(library.centered == first && !library.isOn(first))
            await Self.click(CGPoint(x: 310, y: cards), in: window)
            #expect(library.isOn(first), "\(first)")

            // Dragged like a page.
            var at = CGPoint(x: 400, y: cards)
            Self.send(.leftMouseDown, at: at, in: window)
            for _ in 0..<20 {
                at.x -= 9
                Self.send(.leftMouseDragged, at: at, in: window)
                await settle(seconds: 0.012)
            }
            await settle(seconds: 0.15)
            Self.send(.leftMouseUp, at: at, in: window)
            await settle(seconds: 0.6)
            #expect(await settles { !library.wheel.isMoving })
            #expect(library.wheel.centered == start + 1)

            library.query = "battery"
            await settle(seconds: 0.6)
            #expect(await settles { !library.wheel.isMoving })
            #expect(library.centered == .widget(.battery))
            model.notchStatus = .closed
        }
    }

    private struct Host: View {
        let model: AppModel
        var body: some View {
            ToolHomePanelView(host: model.tools, home: .tools, isLive: false)
                .environment(\.toolCardEditing, model.toolCardEditing)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// Takes a click without having the keyboard, as the notch does. macOS 26
    /// gives a page with a text field no taps or drags otherwise.
    private final class ClickableHost<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    static func window(_ view: some View, size: CGSize) -> NSWindow {
        let host = ClickableHost(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: HarnessHeadless.offscreenOffsetX, y: 0), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        return window
    }

    static func click(_ point: CGPoint, in window: NSWindow) async {
        send(.leftMouseDown, at: point, in: window)
        await settle(seconds: 0.05)
        send(.leftMouseUp, at: point, in: window)
        await settle(seconds: 0.2)
    }

    static func send(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        window.sendEvent(event)
    }
}
