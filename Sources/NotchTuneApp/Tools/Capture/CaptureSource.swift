// Ported from Vorssaint (Services/QuickTools/ScreenshotCaptureEngine.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ScreenCaptureKit

struct CaptureStillOptions: Equatable, Sendable {
    var showsCursor = false
    /// Leaves every NotchTune window out, not only the capture tools' own.
    var hidesNotchTune = true
    /// The capture tools' windows, never in the picture.
    var ownTools: Set<CGWindowID> = []
}

enum CaptureFailure: Error, Equatable {
    /// Screen Recording isn't allowed.
    case notAllowed
    /// The window or display is gone.
    case gone
    case microphone
    case failed

    init(_ error: any Error) {
        if let failure = error as? CaptureFailure {
            self = failure
        } else if (error as NSError).domain == SCStreamErrorDomain,
                  (error as NSError).code == SCStreamError.Code.userDeclined.rawValue {
            self = .notAllowed
        } else {
            self = .failed
        }
    }

    var message: String {
        switch self {
        case .notAllowed: "\(PermissionKind.screenRecording.title) isn't allowed yet. See Settings › Permissions."
        case .gone: "That window or display is no longer there."
        case .microphone: "The microphone couldn't be opened, so nothing was recorded."
        case .failed: "The screen couldn't be captured. Try again."
        }
    }
}

/// Takes one picture of the screen. Injected, so tests never capture.
protocol CaptureStillSource: Sendable {
    func picture(of target: CaptureTarget, options: CaptureStillOptions) async throws -> CaptureImage
}

/// One frame from ScreenCaptureKit; no stream is ever left running.
struct ScreenStillSource: CaptureStillSource {
    func picture(of target: CaptureTarget, options: CaptureStillOptions) async throws -> CaptureImage {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let filter = try Self.filter(for: target, in: content, hidesNotchTune: options.hidesNotchTune, ownTools: options.ownTools)
            let configuration = SCStreamConfiguration()
            configuration.showsCursor = options.showsCursor
            configuration.colorSpaceName = CGColorSpace.sRGB
            configuration.captureResolution = .best
            let scale = CGFloat(filter.pointPixelScale)
            var size = filter.contentRect.size
            switch target {
            case .area(let area):
                // Whole pixels, or the picture comes out resampled.
                let bounds = CGRect(origin: .zero, size: size)
                let pixels = CGRect(
                    x: area.rect.minX * scale, y: area.rect.minY * scale,
                    width: area.rect.width * scale, height: area.rect.height * scale
                ).integral
                let rect = CGRect(
                    x: pixels.minX / scale, y: pixels.minY / scale, width: pixels.width / scale, height: pixels.height / scale
                ).intersection(bounds)
                guard !rect.isNull, !rect.isEmpty else { throw CaptureFailure.gone }
                configuration.sourceRect = rect
                size = rect.size
            case .window:
                // The shadow is drawn afterwards; the part of a window past
                // the display's edge still belongs to it.
                configuration.ignoreShadowsSingleWindow = true
                configuration.ignoreGlobalClipSingleWindow = true
                configuration.shouldBeOpaque = false
                configuration.backgroundColor = .clear
                configuration.showsCursor = false
            case .display:
                break
            }
            configuration.width = max(1, Int((size.width * scale).rounded()))
            configuration.height = max(1, Int((size.height * scale).rounded()))
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            return CaptureImage(image: image, scale: scale)
        } catch {
            throw CaptureFailure(error)
        }
    }

    static func filter(
        for target: CaptureTarget, in content: SCShareableContent, hidesNotchTune: Bool, ownTools: Set<CGWindowID>
    ) throws -> SCContentFilter {
        let displayID: CGDirectDisplayID
        switch target {
        case .window(let id, _):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureFailure.gone }
            return SCContentFilter(desktopIndependentWindow: window)
        case .area(let area): displayID = area.display
        case .display(let id): displayID = id
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureFailure.gone }
        let own = content.windows.filter { $0.owningApplication?.processID == getpid() }
        if hidesNotchTune, let app = own.compactMap(\.owningApplication).first {
            // By app rather than by window, so one that opens mid-recording
            // stays out as well.
            return SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
        }
        return SCContentFilter(display: display, excludingWindows: own.filter { ownTools.contains($0.windowID) })
    }
}

/// The windows and displays to pick from: names and frames only, no pixels.
enum CaptureWindows {
    static func pickable(hidesNotchTune: Bool, ownTools: Set<CGWindowID>) -> [CaptureWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        let windows = list.compactMap(window)
        let decorations = CaptureGeometry.decorations(frontToBack: windows)
        return windows.filter { window in
            !decorations.contains(window.id) && window.frame.width >= 40 && window.frame.height >= 40
                && (window.owner != getpid() || (!hidesNotchTune && !ownTools.contains(window.id)))
        }
    }

    /// Ordinary windows only, so the menu bar or the Dock can't be picked.
    static func window(_ entry: [String: Any]) -> CaptureWindow? {
        guard entry[kCGWindowLayer as String] as? Int == 0,
              let owner = entry[kCGWindowOwnerPID as String] as? pid_t,
              let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { return nil }
        if let alpha = entry[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { return nil }
        return CaptureWindow(
            id: id, owner: owner, frame: frame, isUntitled: (entry[kCGWindowName as String] as? String)?.isEmpty ?? true
        )
    }

    static func exists(_ id: CGWindowID) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] else { return false }
        return !list.isEmpty
    }

    static func exists(display: CGDirectDisplayID) -> Bool {
        CGDisplayIsActive(display) != 0
    }
}

@MainActor
extension NSScreen {
    var captureDisplayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static var captureUnderPointer: NSScreen? {
        let point = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(point, $0.frame, false) } ?? main ?? screens.first
    }
}
