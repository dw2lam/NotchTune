import AppKit
import SwiftUI

struct ShelfMenuItem: Identifiable {
    /// Empty for a divider.
    let title: String
    let action: () -> Void
    var id: String { title }
}

/// SwiftUI drags one thing at a time and never says where it went, so a
/// tile's clicks, drags and menu are AppKit's. Lay it over the tile.
struct ShelfDragSource: NSViewRepresentable {
    /// Already on the shelf, so the shelf doesn't take it back.
    var isShelfItem = false
    /// What's dragged, and the picture under the pointer.
    let things: () -> [(any NSPasteboardWriting, NSImage?)]
    var operations: NSDragOperation = .copy
    let menu: () -> [ShelfMenuItem]
    let onClick: () -> Void
    var onOpen: () -> Void = {}
    var onFinish: (NSDragOperation) -> Void = { _ in }

    func makeNSView(context: Context) -> ShelfDragView { ShelfDragView() }

    func updateNSView(_ view: ShelfDragView, context: Context) {
        view.source = self
        view.isShelfItem = isShelfItem
    }
}

final class ShelfDragView: NSView, NSDraggingSource {
    var source: ShelfDragSource?
    var isShelfItem = false
    private var pressedAt: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    override func mouseDown(with event: NSEvent) { pressedAt = event.locationInWindow }

    override func mouseUp(with event: NSEvent) {
        guard pressedAt != nil else { return }
        pressedAt = nil
        if event.clickCount == 2 { source?.onOpen() } else if event.clickCount == 1 { source?.onClick() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressedAt, let source,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4
        else { return }
        pressedAt = nil
        let things = source.things()
        guard !things.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dragged = things.enumerated().map { index, thing in
            let item = NSDraggingItem(pasteboardWriter: thing.0)
            let shift = CGFloat(min(index, 4)) * 4
            item.setDraggingFrame(
                CGRect(x: point.x - 24 + shift, y: point.y - 24 - shift, width: 48, height: 48),
                contents: thing.1 ?? NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: nil)
            )
            return item
        }
        let session = beginDraggingSession(with: dragged, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let items = source?.menu(), !items.isEmpty else { return nil }
        let menu = NSMenu()
        for item in items { menu.addItem(item.title.isEmpty ? .separator() : ShelfActionMenuItem(item)) }
        return menu
    }

    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? source?.operations ?? .copy : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        source?.onFinish(operation)
    }
}

private final class ShelfActionMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ item: ShelfMenuItem) {
        run = item.action
        super.init(title: item.title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func fire() { run() }
}
