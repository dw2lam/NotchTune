// Ported from Vorssaint (Services/Switcher/WindowPreviewProvider.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ScreenCaptureKit

/// Small pictures of windows, kept in memory only and only while a feature
/// that shows them is on. A window that can't be captured right now
/// (minimized, parked by Stage Manager) keeps its last picture.
@MainActor
@Observable
final class WindowThumbnails {
    private(set) var images: [CGWindowID: CGImage] = [:]
    @ObservationIgnored private var lastUsed: [CGWindowID: Date] = [:]
    @ObservationIgnored private let system: WindowSystem
    private static let limit = 48

    init(system: WindowSystem) {
        self.system = system
    }

    /// Takes new pictures of `windows`, again every `interval` until the
    /// task is cancelled. Never asks for Screen Recording.
    func keepFresh(_ windows: [AppWindow], maxPixels: CGFloat, every interval: Duration = .milliseconds(1500)) -> Task<Void, Never>? {
        let targets = windows.filter { !$0.isMinimized && !$0.isHidden }
            .compactMap { window in window.windowID.map { WindowCaptureTarget(id: $0, size: window.frame.size) } }
        guard !targets.isEmpty, system.canCapture() else { return nil }
        return Task { [weak self, system] in
            while !Task.isCancelled {
                await system.capture(targets, maxPixels) { [weak self] id, image in self?.store(image, id) }
                try? await Task.sleep(for: interval)
            }
        }
    }

    func clear() {
        images = [:]
        lastUsed = [:]
    }

    private func store(_ image: CGImage, _ id: CGWindowID) {
        guard !Task.isCancelled else { return }
        images[id] = image
        lastUsed[id] = Date()
        guard images.count > Self.limit, let oldest = lastUsed.min(by: { $0.value < $1.value })?.key else { return }
        images[oldest] = nil
        lastUsed[oldest] = nil
    }
}

struct WindowCaptureTarget: Equatable, Sendable {
    let id: CGWindowID
    let size: CGSize
}

enum WindowCapture {
    @Sendable
    static func live(
        _ targets: [WindowCaptureTarget], _ maxPixels: CGFloat, _ deliver: @escaping @MainActor (CGWindowID, CGImage) -> Void
    ) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
        let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        for target in targets {
            guard !Task.isCancelled else { return }
            guard let window = windows[target.id], window.frame.width > 1, window.frame.height > 1,
                  !looksParked(captured: window.frame.size, listed: target.size)
            else { continue }
            let scale = min(1, maxPixels / max(window.frame.width, window.frame.height))
            let configuration = SCStreamConfiguration()
            configuration.width = max(1, Int((window.frame.width * scale).rounded()))
            configuration.height = max(1, Int((window.frame.height * scale).rounded()))
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            let filter = SCContentFilter(desktopIndependentWindow: window)
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            else { continue }
            await deliver(target.id, image)
        }
    }

    /// Stage Manager keeps parked windows as small tilted pictures, and a
    /// capture returns that picture rather than the window.
    static func looksParked(captured: CGSize, listed: CGSize) -> Bool {
        listed.width > 1 && listed.height > 1
            && (captured.width < listed.width * 0.6 || captured.height < listed.height * 0.6)
    }
}
