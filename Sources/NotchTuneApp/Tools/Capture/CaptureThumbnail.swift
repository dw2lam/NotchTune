// Ported from Vorssaint (Services/QuickTools/ScreenshotQuickPreviewController.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

/// The small card in a corner of the screen after a capture. It leaves on
/// its own unless the pointer is on it.
@MainActor
final class CaptureThumbnailController {
    let panel: CaptureFloatingPanel
    var onClose: (() -> Void)?
    private let corner: ScreenshotOptions.Corner
    private let seconds: Int
    private var leaving: Task<Void, Never>?
    private var isClosed = false

    init(size: CGSize, corner: ScreenshotOptions.Corner, seconds: Int) {
        self.corner = corner
        self.seconds = seconds
        panel = CaptureFloatingPanel(size: size)
        panel.onCancel = { [weak self] in self?.close() }
    }

    func show(@ViewBuilder _ content: (CaptureThumbnailController) -> some View) {
        panel.contentView = NSHostingView(rootView: content(self).environment(\.colorScheme, .dark))
        if let area = NSScreen.captureUnderPointer?.visibleFrame {
            panel.setFrameOrigin(Self.origin(size: panel.frame.size, in: area, corner: corner))
        }
        panel.appear()
        scheduleLeaving()
    }

    static func origin(size: CGSize, in area: CGRect, corner: ScreenshotOptions.Corner) -> CGPoint {
        CGPoint(x: corner == .left ? area.minX + 4 : area.maxX - size.width - 4, y: area.minY + 4)
    }

    func hover(_ inside: Bool) {
        leaving?.cancel()
        if !inside { scheduleLeaving() }
    }

    private func scheduleLeaving() {
        guard seconds > 0, !isClosed else { return }
        leaving = Task { [weak self, seconds] in
            try? await Task.sleep(for: .seconds(seconds), tolerance: .milliseconds(300))
            if !Task.isCancelled { self?.close() }
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        leaving?.cancel()
        panel.orderOut(nil)
        panel.contentView = nil
        onClose?()
    }
}

@MainActor
struct ScreenshotThumbnailActions {
    var copy: () -> Void = {}
    /// Saves and returns the file; nil when it couldn't.
    var save: () async -> URL? = { nil }
    var reveal: (URL) -> Void = { _ in }
    var annotate: () -> Void = {}
    var pin: () -> Void = {}
    var close: () -> Void = {}
    var dragFile: () -> URL? = { nil }
}

struct ScreenshotThumbnailView: View {
    static let cardSize = CGSize(width: 232, height: 156)
    static var panelSize: CGSize { CGSize(width: cardSize.width + 40, height: cardSize.height + 40) }

    let picture: CaptureImage
    @State var file: URL?
    /// It's on the clipboard already.
    @State var copied = false
    let actions: ScreenshotThumbnailActions
    var onHover: (Bool) -> Void = { _ in }
    /// For renders: the buttons, as if hovered.
    var showsButtons = false
    @State private var isHovered = false
    @State private var isSaving = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var isActive: Bool { isHovered || showsButtons || voiceOver }

    var body: some View {
        CaptureThumbnailCard(image: picture.image, isActive: isActive) {
            VStack(spacing: 7) {
                CapturePillButton(copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc") {
                    actions.copy()
                    copied = true
                }
                if let file {
                    CapturePillButton("Show in Finder", symbol: "folder") { actions.reveal(file) }
                } else {
                    CapturePillButton("Save", symbol: "square.and.arrow.down") {
                        guard !isSaving else { return }
                        isSaving = true
                        Task {
                            file = await actions.save()
                            isSaving = false
                        }
                    }
                }
            }
        } corners: {
            CaptureCornerButton("Close", symbol: "xmark", action: actions.close)
            CaptureCornerButton("Pin to screen", symbol: "pin", action: actions.pin)
            CaptureCornerButton("Annotate", symbol: "pencil.tip", action: actions.annotate)
            ShareLink(item: Image(decorative: picture.image, scale: picture.scale), preview: SharePreview("Screenshot")) {
                CaptureCornerButton.label("square.and.arrow.up")
            }
            .buttonStyle(.plain)
            .help("Share")
            .accessibilityLabel("Share")
        }
        .onTapGesture(count: 2, perform: actions.annotate)
        .onDrag {
            guard let url = file ?? actions.dragFile() else { return NSItemProvider() }
            return NSItemProvider(object: url as NSURL)
        }
        .onHover { inside in
            isHovered = inside
            onHover(inside)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Screenshot, \(picture.image.width) by \(picture.image.height) pixels")
    }
}

/// A picture on a dark card; buttons cover it while the pointer is there.
struct CaptureThumbnailCard<Center: View, Corners: View>: View {
    let image: CGImage?
    let isActive: Bool
    @ViewBuilder let center: Center
    /// Up to four, in the order top left, top right, bottom left, bottom right.
    @ViewBuilder let corners: Corners

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            shape.fill(Color(white: 0.11))
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(7)
            }
            if isActive {
                shape.fill(Color.black.opacity(0.58))
                center
                CaptureCornersLayout { corners }.padding(8)
            }
        }
        .frame(width: ScreenshotThumbnailView.cardSize.width, height: ScreenshotThumbnailView.cardSize.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(V6Palette.paper.opacity(0.18), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.4), radius: 11, y: 5)
        .padding(20)
        .contentShape(shape)
    }
}

/// Puts its views in the corners.
struct CaptureCornersLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let places: [(CGPoint, UnitPoint)] = [
            (CGPoint(x: bounds.minX, y: bounds.minY), .topLeading), (CGPoint(x: bounds.maxX, y: bounds.minY), .topTrailing),
            (CGPoint(x: bounds.minX, y: bounds.maxY), .bottomLeading), (CGPoint(x: bounds.maxX, y: bounds.maxY), .bottomTrailing),
        ]
        for (view, place) in zip(subviews, places) { view.place(at: place.0, anchor: place.1, proposal: .unspecified) }
    }
}

struct CapturePillButton: View {
    let title: String
    let symbol: String
    var isDisabled = false
    let action: () -> Void
    @State private var isHovered = false

    init(_ title: String, symbol: String, isDisabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(V6Palette.ink)
                .padding(.horizontal, 12)
                .frame(height: 25)
                .background(Capsule().fill(V6Palette.paper.opacity(isHovered ? 1 : 0.88)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isDisabled ? 0.5 : 1)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }
}

struct CaptureCornerButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    static func label(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(V6Palette.paper)
            .frame(width: 25, height: 25)
            .background(Circle().fill(Color.black.opacity(0.55)))
            .overlay(Circle().strokeBorder(V6Palette.paper.opacity(0.16), lineWidth: 0.75))
            .contentShape(Circle())
    }

    var body: some View {
        Button(action: action) { Self.label(symbol) }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
    }
}
