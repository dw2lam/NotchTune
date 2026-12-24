import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The open notch changing size, and what's behind its usage numbers.
@MainActor
@Suite(.serialized)
struct OpenNotchMotionTests {
    // MARK: The outline glides, the window steps

    @Test
    func theWindowHoldsBothSizes() {
        let small = NSRect(x: 100, y: 500, width: 400, height: 300), tall = NSRect(x: 0, y: 200, width: 600, height: 600)
        #expect(OverlayPanelController.frameHolding(small, tall) == tall)
        #expect(OverlayPanelController.frameHolding(tall, small) == tall, "it shrinks once the outline is there")
        // Wider one way and taller the other: still from the same top and middle.
        let wide = NSRect(x: 0, y: 700, width: 600, height: 100)
        #expect(OverlayPanelController.frameHolding(small, wide) == NSRect(x: 0, y: 500, width: 600, height: 300))
    }

    @Test
    func theOutlineGlidesFromOneSizeToTheOther() {
        var shape = GrowingNotchShape(
            progress: 1, compactW: 200, compactH: 32, expandedW: 600, expandedH: 300, compactLeftWingWidth: 0, compactNotchGapWidth: 0
        )
        let from = shape.animatableData
        shape.expandedH = 500
        shape.expandedW = 640
        var step = shape.animatableData - from
        step.scale(by: 0.5)
        shape.animatableData = from + step
        #expect(shape.expandedH == 400 && shape.expandedW == 620 && shape.progress == 1 && shape.compactW == 200)
        // In a window that's still as tall as before.
        let box = shape.path(in: CGRect(x: 0, y: 0, width: 640, height: 500)).boundingRect
        #expect(abs(box.height - 400) < 0.5 && abs(box.midX - 320) < 0.5)
    }

    // MARK: A force click

    private func press(_ type: NSEvent.EventType, at point: NSPoint = NSPoint(x: 5, y: 5), flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    @Test
    func aClickAndAForceClickAreTwoThings() throws {
        let view = DeepPressView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        var clicks = 0, opened = 0, downs: [Bool] = []
        view.click = { clicks += 1 }
        view.deep = { opened += 1 }
        view.onDown = { downs.append($0) }

        view.mouseDown(with: try press(.leftMouseDown))
        view.mouseUp(with: try press(.leftMouseUp))
        #expect(clicks == 1 && opened == 0 && downs == [true, false])

        // Pressed harder: once, however long it's held, and no click after.
        view.mouseDown(with: try press(.leftMouseDown))
        view.pressed(stage: 1)
        #expect(opened == 0)
        view.pressed(stage: 2)
        view.pressed(stage: 2)
        view.mouseUp(with: try press(.leftMouseUp))
        #expect(clicks == 1 && opened == 1)

        // For a mouse: the other button, or the same with Control.
        view.rightMouseDown(with: try press(.rightMouseDown))
        view.mouseDown(with: try press(.leftMouseDown, flags: .control))
        view.mouseUp(with: try press(.leftMouseUp, flags: .control))
        #expect(clicks == 1 && opened == 3)

        // Slid off it: neither.
        view.mouseDown(with: try press(.leftMouseDown))
        view.mouseDragged(with: try press(.leftMouseDragged, at: NSPoint(x: 200, y: 5)))
        view.mouseUp(with: try press(.leftMouseUp, at: NSPoint(x: 200, y: 5)))
        #expect(clicks == 1 && opened == 3 && !view.isDown)
    }

    @Test
    func holdingItStillOpensItToo() async throws {
        let view = DeepPressView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        var clicks = 0, opened = 0
        view.click = { clicks += 1 }
        view.deep = { opened += 1 }
        view.mouseDown(with: try press(.leftMouseDown))
        let end = Date(timeIntervalSinceNow: 10)
        while opened == 0, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        view.mouseUp(with: try press(.leftMouseUp))
        #expect(clicks == 0 && opened == 1)

        // With nothing behind it, it's a button however it's pressed.
        view.deep = nil
        view.mouseDown(with: try press(.leftMouseDown))
        view.pressed(stage: 2)
        view.mouseUp(with: try press(.leftMouseUp))
        #expect(clicks == 1)
    }

    // MARK: The usage page

    @Test
    func theUsagePageComesAndGoes() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try await withScratchDefaults { defaults in
            let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil)
            usage.start()
            defer { usage.stop() }
            let model = AppModel()
            model.tools = ToolHost(
                defaults: defaults, permissions: PermissionCenter(probe: PermissionProbe(status: { _ in .allowed }, notifications: { .allowed }))
            ) { _ in [AgentUsageModule(usage: usage)] }
            model.tools.store.setEnabled(.agentUsage, true)
            #expect(model.agentUsage === usage)

            // Only from the open notch.
            model.toggleUsagePage()
            #expect(model.shownUsagePage == nil)
            model.overlay.notchStatus = .opened
            model.toggleUsagePage()
            #expect(model.shownUsagePage === usage)
            model.toggleUsagePage()
            #expect(model.shownUsagePage == nil, "the same press again closes it")

            // Another tab, or editing, takes its place.
            model.toggleUsagePage()
            model.islandActiveTab = model.islandActiveTab == .music ? .agents : .music
            #expect(model.shownUsagePage == nil)
            model.toggleUsagePage()
            model.beginEditingNotch()
            #expect(model.shownUsagePage == nil && model.isEditingNotch)
            model.toggleUsagePage()
            #expect(model.shownUsagePage === usage && !model.isEditingNotch)

            // Turned off, there's nothing to show.
            usage.stop()
            #expect(model.agentUsage == nil && model.shownUsagePage == nil)
        }
    }
}
