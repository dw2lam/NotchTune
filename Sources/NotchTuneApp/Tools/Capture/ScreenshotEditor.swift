// Ported from Vorssaint (Services/QuickTools/ScreenshotEditorController.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The annotator: a dark window with a row of tools over the picture.
@MainActor
final class ScreenshotEditorWindow: NSObject, NSWindowDelegate {
    let model: ScreenshotEditorModel
    var onClose: (() -> Void)?
    private(set) var actions: ScreenshotEditorActions
    private var window: ScreenshotEditorNSWindow?

    init(
        picture: CaptureImage, copy: @escaping (CaptureImage) -> Void, save: @escaping (CaptureImage) async -> Bool,
        pin: @escaping (CaptureImage) -> Void, failed: @escaping () -> Void = {}
    ) {
        let model = ScreenshotEditorModel(picture: picture)
        self.model = model
        func finished() -> CaptureImage? {
            model.commitText()
            let picture = model.result
            if picture == nil { failed() }
            return picture
        }
        actions = ScreenshotEditorActions(
            copy: {
                guard let picture = finished() else { return false }
                copy(picture)
                model.markSaved()
                return true
            },
            save: {
                guard !model.isSaving, let picture = finished() else { return false }
                model.isSaving = true
                defer { model.isSaving = false }
                // A large picture takes a while, and can be drawn on meanwhile.
                let saved = model.annotations
                guard await save(picture) else { return false }
                model.markSaved(saved)
                return !model.hasChanges && model.draft == nil && !model.isTyping()
            },
            pin: {
                guard let picture = finished() else { return }
                pin(picture)
                model.markSaved()
            }
        )
        super.init()
        actions.close = { [weak self] in self?.close() }
    }

    func show() {
        let screen = NSScreen.captureUnderPointer?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let window = ScreenshotEditorNSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size(for: model.picture.pointSize, in: screen.size)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Annotate"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.09, alpha: 1)
        window.minSize = CGSize(width: ScreenshotEditorView.minWidth, height: 360)
        window.model = model
        window.actions = actions
        window.delegate = self
        window.contentView = NSHostingView(rootView: ScreenshotEditorView(model: model, actions: actions))
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Room for the picture at its real size, within most of the screen.
    static func size(for picture: CGSize, in screen: CGSize) -> CGSize {
        CGSize(
            width: min(max(picture.width + 48, ScreenshotEditorView.minWidth), screen.width * 0.86),
            height: min(max(picture.height + 48 + ScreenshotEditorView.barHeight, 400), screen.height * 0.88)
        )
    }

    func close() {
        guard let window else { onClose?(); return }
        window.close()
    }

    /// For when the feature is turned off: annotations that went nowhere stay
    /// until the user saves or discards them.
    func closeUnlessEdited() {
        model.commitText()
        if !model.hasChanges { close() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.commitText()
        guard model.hasChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard your annotations?"
        alert.informativeText = "They haven't been copied or saved."
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Keep Editing")
        alert.beginSheetModal(for: sender) { response in
            if response == .alertFirstButtonReturn { sender.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        onClose?()
    }
}

@MainActor
struct ScreenshotEditorActions {
    /// Whether it worked.
    var copy: () -> Bool = { true }
    /// Whether the editor can close: saved, and nothing was added meanwhile.
    var save: () async -> Bool = { true }
    var pin: () -> Void = {}
    var close: () -> Void = {}
}

/// NotchTune has no Edit menu, so the window takes the usual keys itself.
private final class ScreenshotEditorNSWindow: NSWindow {
    var model: ScreenshotEditorModel?
    var actions: ScreenshotEditorActions?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // A text being typed keeps its own ⌘C, ⌘Z and so on.
        guard !(firstResponder is NSText), event.modifierFlags.contains(.command), let model, let actions else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z": event.modifierFlags.contains(.shift) ? model.redo() : model.undo()
        case "c": _ = actions.copy()
        case "s": Task { if await actions.save() { close() } }
        case "w": performClose(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) { performClose(nil) }
}

struct ScreenshotEditorView: View {
    static let barHeight: CGFloat = 52
    static let minWidth: CGFloat = 1010

    @Bindable var model: ScreenshotEditorModel
    let actions: ScreenshotEditorActions
    /// The annotations as they were last copied.
    @State private var copied: [ScreenshotAnnotation]?

    var body: some View {
        VStack(spacing: 0) {
            bar
                .frame(height: Self.barHeight)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.35))
            ScreenshotCanvas(model: model)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(white: 0.09))
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var bar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                tool(.select, "Select and move", "cursorarrow")
                ForEach(ScreenshotAnnotation.Kind.allCases, id: \.self) { kind in
                    tool(.draw(kind), kind.title, kind.symbol)
                }
            }
            divider
            HStack(spacing: 5) {
                ForEach(ScreenshotAnnotation.Ink.allCases, id: \.self, content: swatch)
            }
            HStack(spacing: 2) {
                ForEach(ScreenshotEditorModel.widths, id: \.self, content: thickness)
            }
            divider
            icon("arrow.uturn.backward", "Undo", isOn: false, action: model.undo).disabled(!model.canUndo).opacity(model.canUndo ? 1 : 0.35)
            Spacer(minLength: 8)
            icon("pin", "Pin to screen", isOn: false, action: actions.pin)
            let isCopied = copied == model.annotations
            CapturePillButton(isCopied ? "Copied" : "Copy", symbol: isCopied ? "checkmark" : "doc.on.doc") {
                if actions.copy() { copied = model.annotations }
            }
            CapturePillButton("Save", symbol: "square.and.arrow.down", isDisabled: model.isSaving) {
                Task { if await actions.save() { actions.close() } }
            }
        }
        .padding(.leading, 82) // The window's own buttons.
        .padding(.trailing, 14)
    }

    private var divider: some View {
        Rectangle().fill(V6Palette.paper.opacity(0.14)).frame(width: 1, height: 20)
    }

    private func tool(_ tool: ScreenshotEditorModel.Tool, _ title: String, _ symbol: String) -> some View {
        icon(symbol, title, isOn: model.tool == tool) { model.tool = tool }
    }

    private func icon(_ symbol: String, _ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isOn ? V6Palette.ink : V6Palette.paper.opacity(0.82))
                .frame(width: 29, height: 27)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(V6Palette.paper.opacity(isOn ? 0.92 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func swatch(_ ink: ScreenshotAnnotation.Ink) -> some View {
        Button { model.ink = ink } label: {
            Circle()
                .fill(Color(nsColor: ink.color))
                .overlay(Circle().strokeBorder(V6Palette.paper.opacity(0.28), lineWidth: 0.75))
                .frame(width: 15, height: 15)
                .padding(2.5)
                .overlay(Circle().strokeBorder(V6Palette.paper.opacity(model.ink == ink ? 0.95 : 0), lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(ink.rawValue.capitalized)
        .accessibilityLabel(ink.rawValue.capitalized)
        .accessibilityAddTraits(model.ink == ink ? .isSelected : [])
    }

    private func thickness(_ width: CGFloat) -> some View {
        let title = width == 2 ? "Thin" : width == 4 ? "Medium" : "Thick"
        return Button { model.width = width } label: {
            Capsule()
                .fill(V6Palette.paper.opacity(model.width == width ? 0.95 : 0.45))
                .frame(width: 15, height: width)
                .frame(width: 23, height: 27)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(model.width == width ? .isSelected : [])
    }
}

extension ScreenshotAnnotation.Kind {
    var title: String {
        switch self {
        case .arrow: "Arrow"
        case .line: "Line"
        case .box: "Box"
        case .oval: "Oval"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .text: "Text"
        case .blur: "Blur"
        case .cover: "Cover up"
        }
    }

    var symbol: String {
        switch self {
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .box: "rectangle"
        case .oval: "circle"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .blur: "squareshape.split.3x3"
        case .cover: "rectangle.fill"
        }
    }
}

struct ScreenshotCanvas: NSViewRepresentable {
    let model: ScreenshotEditorModel

    func makeNSView(context: Context) -> ScreenshotCanvasView { ScreenshotCanvasView(model: model) }

    func updateNSView(_ view: ScreenshotCanvasView, context: Context) {
        // Reading them here is what brings the view back when they change.
        _ = (model.visible, model.selected, model.tool)
        view.refresh()
    }
}

/// The picture, scaled to fit, with the annotations on a layer of their own
/// that redraws only when one changes.
final class ScreenshotCanvasView: NSView, NSTextFieldDelegate {
    private let model: ScreenshotEditorModel
    private let imageLayer = CALayer()
    private let ink: InkView
    private var field: NSTextField?
    private var fieldPoint: CGPoint = .zero

    init(model: ScreenshotEditorModel) {
        self.model = model
        ink = InkView(model: model)
        super.init(frame: .zero)
        wantsLayer = true
        imageLayer.contents = model.picture.image
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)
        addSubview(ink)
        model.commitText = { [weak self] in self?.finishText() }
        model.isTyping = { [weak self] in self?.field != nil }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Screenshot being annotated")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Where the picture sits, never larger than its real size.
    var pictureFrame: CGRect {
        let size = model.picture.pointSize
        let factor = min(1, bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
        let fitted = CGSize(width: size.width * factor, height: size.height * factor)
        return CGRect(x: (bounds.width - fitted.width) / 2, y: (bounds.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }

    /// Image pixels per point on screen.
    private var ratio: CGFloat { CGFloat(model.picture.image.width) / max(pictureFrame.width, 1) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = pictureFrame
        CATransaction.commit()
        ink.frame = pictureFrame
        ink.needsDisplay = true
    }

    func refresh() {
        ink.needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        let cursor: NSCursor = switch model.tool {
        case .select: .arrow
        case .draw(.text): .iBeam
        case .draw: .crosshair
        }
        addCursorRect(pictureFrame, cursor: cursor)
    }

    private func imagePoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil), frame = pictureFrame
        return CGPoint(
            x: min(max(0, (point.x - frame.minX) * ratio), model.imageSize.width),
            y: min(max(0, (point.y - frame.minY) * ratio), model.imageSize.height)
        )
    }

    override func mouseDown(with event: NSEvent) {
        if field != nil { return finishText() }
        window?.makeFirstResponder(self)
        let point = imagePoint(event)
        if model.tool == .draw(.text) { startText(at: point) } else { model.begin(at: point) }
    }

    override func mouseDragged(with event: NSEvent) {
        model.drag(to: imagePoint(event), straight: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) { model.end() }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Delete, kVK_ForwardDelete: model.deleteSelected()
        case kVK_Escape where model.selected != nil: model.selected = nil
        case kVK_Escape: window?.performClose(nil)
        default: super.keyDown(with: event)
        }
    }

    // MARK: Text

    private func startText(at point: CGPoint) {
        let item = ScreenshotAnnotation(kind: .text, points: [point], ink: model.ink, width: model.width * model.picture.scale)
        let size = item.font.pointSize / ratio
        let field = NSTextField(frame: CGRect(
            x: pictureFrame.minX + point.x / ratio - 2, y: pictureFrame.minY + point.y / ratio - 2,
            width: max(80, pictureFrame.maxX - point.x / ratio - pictureFrame.minX), height: ceil(size * 1.3) + 4
        ))
        field.font = .systemFont(ofSize: size, weight: .semibold)
        field.textColor = item.ink.color
        field.drawsBackground = false
        field.isBordered = false
        field.focusRingType = .none
        field.placeholderString = "Type, then press Return"
        field.delegate = self
        field.setAccessibilityLabel("Text to add")
        addSubview(field)
        window?.makeFirstResponder(field)
        self.field = field
        fieldPoint = point
    }

    private func finishText(keeping: Bool = true) {
        guard let field else { return }
        self.field = nil // First: taking it away ends editing once more.
        let text = field.stringValue
        field.removeFromSuperview()
        if keeping { model.addText(text, at: fieldPoint) }
        window?.makeFirstResponder(self)
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        finishText(keeping: false)
        return true
    }

    private final class InkView: NSView {
        private let model: ScreenshotEditorModel

        init(model: ScreenshotEditorModel) {
            self.model = model
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext, bounds.width > 0 else { return }
            context.saveGState()
            context.clip(to: bounds)
            let scale = bounds.width / model.imageSize.width
            context.scaleBy(x: scale, y: scale)
            ScreenshotRenderer.draw(model.visible, mosaic: model.needsMosaic ? model.mosaic : nil, imageSize: model.imageSize, in: context)
            context.restoreGState()
            if let item = model.annotations.first(where: { $0.id == model.selected }) {
                let frame = item.bounds
                let rect = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale)
                    .insetBy(dx: -4, dy: -4)
                context.setStrokeColor(NSColor.controlAccentColor.cgColor)
                context.setLineWidth(1.25)
                context.setLineDash(phase: 0, lengths: [4, 3])
                context.stroke(rect)
            }
        }
    }
}
