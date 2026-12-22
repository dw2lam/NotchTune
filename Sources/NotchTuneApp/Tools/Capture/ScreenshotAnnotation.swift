// Ported from Vorssaint (Services/QuickTools/ScreenshotRenderer.swift, ScreenshotSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

/// Something drawn on a screenshot. Points are image pixels from the top left.
struct ScreenshotAnnotation: Identifiable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case arrow, line, box, oval, pen, highlighter, text, blur, cover
    }

    enum Ink: String, CaseIterable, Sendable {
        case red, orange, yellow, green, blue, purple, white, black

        var color: NSColor {
            switch self {
            case .red: NSColor(srgbRed: 0.95, green: 0.24, blue: 0.24, alpha: 1)
            case .orange: NSColor(srgbRed: 0.98, green: 0.55, blue: 0.13, alpha: 1)
            case .yellow: NSColor(srgbRed: 1.0, green: 0.82, blue: 0.16, alpha: 1)
            case .green: NSColor(srgbRed: 0.20, green: 0.74, blue: 0.36, alpha: 1)
            case .blue: NSColor(srgbRed: 0.16, green: 0.52, blue: 0.98, alpha: 1)
            case .purple: NSColor(srgbRed: 0.60, green: 0.36, blue: 0.95, alpha: 1)
            case .white: .white
            case .black: NSColor(white: 0.05, alpha: 1)
            }
        }
    }

    let id: UUID
    var kind: Kind
    var points: [CGPoint]
    var ink: Ink
    /// Line width in image pixels; a text's size is six times this.
    var width: CGFloat
    var text = ""

    init(id: UUID = UUID(), kind: Kind, points: [CGPoint], ink: Ink = .red, width: CGFloat = 6, text: String = "") {
        self.id = id
        self.kind = kind
        self.points = points
        self.ink = ink
        self.width = width
        self.text = text
    }

    var start: CGPoint { points.first ?? .zero }
    var end: CGPoint { points.last ?? .zero }

    var corners: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var font: NSFont { .systemFont(ofSize: width * 6, weight: .semibold) }

    var attributedText: NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink.color])
    }

    /// The space it takes, for hit testing and the selection frame.
    var bounds: CGRect {
        switch kind {
        case .text:
            return CGRect(origin: start, size: attributedText.size())
        case .blur, .cover:
            return corners
        case .pen, .highlighter:
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return .null }
            let pad = strokeWidth / 2
            return CGRect(x: left, y: top, width: right - left, height: bottom - top).insetBy(dx: -pad, dy: -pad)
        case .arrow:
            return corners.insetBy(dx: -width * 2.2, dy: -width * 2.2)
        case .line, .box, .oval:
            return corners.insetBy(dx: -width / 2, dy: -width / 2)
        }
    }

    var strokeWidth: CGFloat { kind == .highlighter ? width * 4 : width }

    /// Too small to be meant: a click, not a drag.
    var isNegligible: Bool {
        switch kind {
        case .text: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .pen, .highlighter: points.count < 2
        case .arrow, .line: hypot(end.x - start.x, end.y - start.y) < 4
        case .box, .oval, .blur, .cover: corners.width < 4 || corners.height < 4
        }
    }

    mutating func move(by delta: CGSize) {
        points = points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
    }

    /// Whether a click at `point` picks it, `slack` pixels off at most.
    func isHit(_ point: CGPoint, slack: CGFloat) -> Bool {
        switch kind {
        case .text, .blur, .cover:
            return bounds.insetBy(dx: -slack, dy: -slack).contains(point)
        case .arrow, .line, .pen, .highlighter:
            let reach = strokeWidth / 2 + slack
            guard points.count > 1 else { return hypot(point.x - start.x, point.y - start.y) <= reach }
            return zip(points, points.dropFirst()).contains { Self.distance(from: point, to: $0, $1) <= reach }
        case .box:
            // Only its line, so what's inside can still be picked.
            let reach = width / 2 + slack
            return corners.insetBy(dx: -reach, dy: -reach).contains(point) && !corners.insetBy(dx: reach, dy: reach).contains(point)
        case .oval:
            let rect = corners
            guard rect.width > 0, rect.height > 0 else { return false }
            let reach = width / 2 + slack
            func inside(_ rect: CGRect) -> Bool {
                guard rect.width > 0, rect.height > 0, !rect.isNull else { return false }
                let x = (point.x - rect.midX) / (rect.width / 2), y = (point.y - rect.midY) / (rect.height / 2)
                return x * x + y * y <= 1
            }
            return inside(rect.insetBy(dx: -reach, dy: -reach)) && !inside(rect.insetBy(dx: reach, dy: reach))
        }
    }

    static func distance(from point: CGPoint, to a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        let t = length == 0 ? 0 : min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length))
        return hypot(point.x - a.x - t * dx, point.y - a.y - t * dy)
    }
}

enum ScreenshotRenderer {
    /// How coarse the blur is: large enough that text can't be made out, or
    /// worked back, at any capture size.
    static func blockSize(for size: CGSize, scale: CGFloat) -> CGFloat {
        max(10 * max(scale, 1), (min(size.width, size.height) / 60).rounded())
    }

    /// The picture averaged into blocks, one pixel each. Made once per
    /// editor; blurred areas are cut from it.
    static func mosaic(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let block = blockSize(for: size, scale: scale)
        return CaptureFiles.resized(image, to: CGSize(width: max(1, size.width / block), height: max(1, size.height / block)))
    }

    /// Draws into a context whose units are image pixels, top left origin.
    static func draw(_ annotations: [ScreenshotAnnotation], mosaic: CGImage?, imageSize: CGSize, in context: CGContext) {
        // Blurs and covers go under the rest, so an arrow can point at one.
        for annotation in annotations where [.blur, .cover].contains(annotation.kind) {
            draw(annotation, mosaic: mosaic, imageSize: imageSize, in: context)
        }
        for annotation in annotations where ![.blur, .cover].contains(annotation.kind) {
            draw(annotation, mosaic: mosaic, imageSize: imageSize, in: context)
        }
    }

    private static func draw(_ item: ScreenshotAnnotation, mosaic: CGImage?, imageSize: CGSize, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        let color = item.ink.color.cgColor
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(item.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch item.kind {
        case .arrow: drawArrow(item, in: context)
        case .line:
            context.move(to: item.start)
            context.addLine(to: item.end)
            context.strokePath()
        case .box:
            context.addPath(CGPath(
                roundedRect: item.corners, cornerWidth: min(item.width, item.corners.width / 2),
                cornerHeight: min(item.width, item.corners.height / 2), transform: nil
            ))
            context.strokePath()
        case .oval:
            context.strokeEllipse(in: item.corners)
        case .pen, .highlighter:
            if item.kind == .highlighter {
                context.setAlpha(0.42)
                context.setLineCap(.butt)
            }
            context.addPath(smooth(item.points))
            context.strokePath()
        case .text:
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            context.setShadow(offset: .zero, blur: item.width * 0.8, color: CGColor(gray: item.ink == .black ? 1 : 0, alpha: 0.45))
            item.attributedText.draw(at: item.start)
            NSGraphicsContext.current = previous
        case .cover:
            context.fill(item.corners)
        case .blur:
            guard let mosaic else { context.fill(item.corners); return }
            context.clip(to: item.corners)
            context.interpolationQuality = .none
            context.translateBy(x: 0, y: imageSize.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(mosaic, in: CGRect(origin: .zero, size: imageSize))
        }
    }

    /// A tapered shaft and a solid head.
    private static func drawArrow(_ item: ScreenshotAnnotation, in context: CGContext) {
        let length = hypot(item.end.x - item.start.x, item.end.y - item.start.y)
        guard length > 1 else { return }
        let head = min(item.width * 4.2, length * 0.6), half = head * 0.52, neck = item.width * 0.62, tail = item.width * 0.28
        context.translateBy(x: item.start.x, y: item.start.y)
        context.rotate(by: atan2(item.end.y - item.start.y, item.end.x - item.start.x))
        context.setShadow(offset: .zero, blur: item.width * 0.7, color: CGColor(gray: 0, alpha: 0.35))
        let path = CGMutablePath()
        path.addLines(between: [
            CGPoint(x: 0, y: -tail), CGPoint(x: length - head * 0.86, y: -neck), CGPoint(x: length - head, y: -half),
            CGPoint(x: length, y: 0),
            CGPoint(x: length - head, y: half), CGPoint(x: length - head * 0.86, y: neck), CGPoint(x: 0, y: tail),
        ])
        path.closeSubpath()
        context.addPath(path)
        context.fillPath()
    }

    /// Curves through the middles of the drawn points.
    static func smooth(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        for (a, b) in zip(points.dropFirst(), points.dropFirst(2)) {
            path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        if let last = points.last { path.addLine(to: last) }
        return path
    }

    /// The finished picture, at the capture's full size. Nil when there's no
    /// memory for it: the bare picture would show what was covered.
    static func flatten(_ picture: CaptureImage, _ annotations: [ScreenshotAnnotation]) -> CaptureImage? {
        guard !annotations.isEmpty else { return picture }
        let size = CGSize(width: picture.image.width, height: picture.image.height)
        guard let context = CaptureFiles.context(width: picture.image.width, height: picture.image.height) else { return nil }
        context.draw(picture.image, in: CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        draw(annotations, mosaic: annotations.contains { $0.kind == .blur } ? mosaic(picture.image, scale: picture.scale) : nil, imageSize: size, in: context)
        return context.makeImage().map { CaptureImage(image: $0, scale: picture.scale) }
    }
}

/// The annotator's state: tools, selection, undo.
@MainActor
@Observable
final class ScreenshotEditorModel {
    enum Tool: Hashable { case select, draw(ScreenshotAnnotation.Kind) }

    let picture: CaptureImage
    var tool: Tool = .draw(.arrow) { didSet { if tool != .select { selected = nil } } }
    var ink = ScreenshotAnnotation.Ink.red { didSet { restyle { $0.ink = ink } } }
    /// Line width in points; drawn at the picture's scale.
    var width: CGFloat = 4 { didSet { restyle { $0.width = width * picture.scale } } }
    private(set) var annotations: [ScreenshotAnnotation] = []
    var selected: UUID?
    /// The one being drawn.
    private(set) var draft: ScreenshotAnnotation?
    /// The annotations as last copied, saved or pinned.
    private var exported: [ScreenshotAnnotation] = []
    var hasChanges: Bool { annotations != exported }
    var isSaving = false
    private var undoStack: [[ScreenshotAnnotation]] = []
    private var redoStack: [[ScreenshotAnnotation]] = []
    @ObservationIgnored private var moveStart: (point: CGPoint, annotations: [ScreenshotAnnotation])?
    @ObservationIgnored private(set) lazy var mosaic = ScreenshotRenderer.mosaic(picture.image, scale: picture.scale)

    static let widths: [CGFloat] = [2, 4, 7]

    init(picture: CaptureImage) {
        self.picture = picture
    }

    var imageSize: CGSize { CGSize(width: picture.image.width, height: picture.image.height) }
    var visible: [ScreenshotAnnotation] { annotations + (draft.map { [$0] } ?? []) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var needsMosaic: Bool { visible.contains { $0.kind == .blur } }

    func begin(at point: CGPoint) {
        switch tool {
        case .select:
            selected = hit(point)?.id
            moveStart = selected == nil ? nil : (point, annotations)
        case .draw(let kind):
            draft = ScreenshotAnnotation(kind: kind, points: [point, point], ink: ink, width: width * picture.scale)
        }
    }

    func drag(to point: CGPoint, straight: Bool = false) {
        if let moveStart, let selected, let index = annotations.firstIndex(where: { $0.id == selected }) {
            annotations = moveStart.annotations
            annotations[index].move(by: CGSize(width: point.x - moveStart.point.x, height: point.y - moveStart.point.y))
            return
        }
        guard var draft else { return }
        switch draft.kind {
        case .pen, .highlighter:
            if draft.points.count == 2, draft.points[0] == draft.points[1] { draft.points.removeLast() }
            draft.points.append(point)
        default:
            draft.points = [draft.start, straight ? Self.straightened(from: draft.start, to: point, kind: draft.kind) : point]
        }
        self.draft = draft
    }

    func end() {
        if let moveStart {
            if moveStart.annotations != annotations { remember(moveStart.annotations) }
            self.moveStart = nil
        }
        guard let draft else { return }
        self.draft = nil
        guard !draft.isNegligible else { return }
        remember(annotations)
        annotations.append(draft)
    }

    /// Shift: lines snap to 45°, boxes to squares.
    static func straightened(from start: CGPoint, to end: CGPoint, kind: ScreenshotAnnotation.Kind) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        if kind == .arrow || kind == .line {
            let length = hypot(dx, dy), step = CGFloat.pi / 4
            let angle = (atan2(dy, dx) / step).rounded() * step
            return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
    }

    /// Adds the text still being typed, if any. Set by the canvas.
    @ObservationIgnored var commitText: () -> Void = {}
    @ObservationIgnored var isTyping: () -> Bool = { false }

    func addText(_ text: String, at point: CGPoint) {
        draft = nil
        let item = ScreenshotAnnotation(kind: .text, points: [point], ink: ink, width: width * picture.scale, text: text)
        guard !item.isNegligible else { return }
        remember(annotations)
        annotations.append(item)
    }

    func cancelDraft() { draft = nil }

    func hit(_ point: CGPoint) -> ScreenshotAnnotation? {
        annotations.last { $0.isHit(point, slack: 5 * picture.scale) }
    }

    func deleteSelected() {
        guard let selected else { return }
        remember(annotations)
        annotations.removeAll { $0.id == selected }
        self.selected = nil
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = last
        selected = nil
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        selected = nil
    }

    func markSaved(_ saved: [ScreenshotAnnotation]? = nil) { exported = saved ?? annotations }

    /// Replaced in tests.
    @ObservationIgnored var render: (CaptureImage, [ScreenshotAnnotation]) -> CaptureImage? = ScreenshotRenderer.flatten
    /// Nil when it couldn't be made.
    var result: CaptureImage? { render(picture, annotations) }

    private func remember(_ previous: [ScreenshotAnnotation]) {
        undoStack.append(previous)
        redoStack = []
    }

    private func restyle(_ change: (inout ScreenshotAnnotation) -> Void) {
        guard let selected, let index = annotations.firstIndex(where: { $0.id == selected }) else { return }
        var item = annotations[index]
        change(&item)
        guard item != annotations[index] else { return }
        remember(annotations)
        annotations[index] = item
    }
}
