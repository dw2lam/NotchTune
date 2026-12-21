import AppKit
import ApplicationServices
import AVFoundation
import CoreBluetooth
import EventKit
import IOKit.hid
import Observation
import UserNotifications

/// Every macOS permission NotchTune can use.
enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case accessibility, inputMonitoring, screenRecording, audioCapture, microphone, camera
    case automation, notifications, calendars, bluetooth, fullDiskAccess

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        case .screenRecording: "Screen Recording"
        case .audioCapture: "System Audio"
        case .microphone: "Microphone"
        case .camera: "Camera"
        case .automation: "Automation"
        case .notifications: "Notifications"
        case .calendars: "Calendars"
        case .bluetooth: "Bluetooth"
        case .fullDiskAccess: "Full Disk Access"
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .inputMonitoring: "keyboard"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .audioCapture: "speaker.wave.2"
        case .microphone: "mic"
        case .camera: "camera"
        case .automation: "gearshape.2"
        case .notifications: "bell.badge"
        case .calendars: "calendar"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .fullDiskAccess: "internaldrive"
        }
    }

    /// What NotchTune does with it.
    var purpose: String {
        switch self {
        case .accessibility: "Jump to the right terminal, move windows, and handle shortcuts, scrolling and pasting."
        case .inputMonitoring: "Notice the keys you turned into shortcuts."
        case .screenRecording: "Take captures you ask for, and show window previews."
        case .audioCapture: "Set each app's volume and draw the live equalizer. Nothing is recorded."
        case .microphone: "Record your voice in screen recordings, and keep your AirPods mic ready."
        case .camera: "Show you in the Mirror tab."
        case .automation: "Control your music player, terminals, Finder and System Events."
        case .notifications: "Tell you when a timer or reminder is up."
        case .calendars: "Give you a heads-up before meetings."
        case .bluetooth: "Show your devices' batteries and noise control."
        case .fullDiskAccess: "Find app leftovers and read recent notifications."
        }
    }

    /// Parts of NotchTune outside Settings › Features that use it.
    var builtInUses: [String] {
        switch self {
        case .accessibility: ["Jump to session"]
        case .microphone: ["Instant Mic"]
        case .camera: ["Mirror"]
        case .automation: ["Music", "Jump to session"]
        case .notifications: ["Reminders"]
        case .calendars: ["Meetings"]
        case .bluetooth: ["Audio"]
        case .inputMonitoring, .screenRecording, .audioCapture, .fullDiskAccess: []
        }
    }

    var settingsURL: URL? {
        let pane: String
        switch self {
        case .accessibility: pane = "Privacy_Accessibility"
        case .inputMonitoring: pane = "Privacy_ListenEvent"
        case .screenRecording: pane = "Privacy_ScreenCapture"
        case .audioCapture: pane = "Privacy_AudioCapture"
        case .microphone: pane = "Privacy_Microphone"
        case .camera: pane = "Privacy_Camera"
        case .automation: pane = "Privacy_Automation"
        case .calendars: pane = "Privacy_Calendars"
        case .bluetooth: pane = "Privacy_Bluetooth"
        case .fullDiskAccess: pane = "Privacy_AllFiles"
        case .notifications:
            return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }
}

enum PermissionStatus: Equatable, Sendable {
    case allowed
    case denied
    case notAsked
    /// macOS has no way to tell without asking (Automation is per app,
    /// system audio is asked for at first use).
    case whenUsed

    var label: String {
        switch self {
        case .allowed: "Allowed"
        case .denied: "Off"
        case .notAsked: "Not asked yet"
        case .whenUsed: "Asked when used"
        }
    }
}

/// Reads permissions without ever prompting; only `request` may ask.
struct PermissionProbe: Sendable {
    var status: @Sendable (PermissionKind) -> PermissionStatus
    var notifications: @Sendable () async -> PermissionStatus

    static let live = PermissionProbe(
        status: { kind in
            switch kind {
            // These two only say yes or no.
            case .accessibility: return AXIsProcessTrusted() ? .allowed : .denied
            case .screenRecording: return CGPreflightScreenCaptureAccess() ? .allowed : .denied
            case .inputMonitoring:
                switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
                case kIOHIDAccessTypeGranted: return .allowed
                case kIOHIDAccessTypeDenied: return .denied
                default: return .notAsked
                }
            case .microphone: return media(.audio)
            case .camera: return media(.video)
            case .calendars:
                switch EKEventStore.authorizationStatus(for: .event) {
                case .fullAccess: return .allowed
                case .notDetermined: return .notAsked
                default: return .denied
                }
            case .bluetooth:
                switch CBManager.authorization {
                case .allowedAlways: return .allowed
                case .notDetermined: return .notAsked
                default: return .denied
                }
            case .fullDiskAccess:
                // Readable only with Full Disk Access; opening it never prompts.
                let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
                let file = open(path, O_RDONLY)
                guard file >= 0 else { return .denied }
                close(file)
                return .allowed
            case .automation, .audioCapture: return .whenUsed
            case .notifications: return .notAsked
            }
        },
        notifications: {
            // Traps outside an app bundle (`swift run`, tests).
            guard Bundle.main.bundleURL.pathExtension == "app" else { return .whenUsed }
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .authorized, .provisional: return .allowed
            case .notDetermined: return .notAsked
            default: return .denied
            }
        }
    )

    private static func media(_ type: AVMediaType) -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }
}

@MainActor
@Observable
final class PermissionCenter {
    private(set) var statuses: [PermissionKind: PermissionStatus] = [:]
    @ObservationIgnored private let probe: PermissionProbe

    init(probe: PermissionProbe = .live) {
        self.probe = probe
    }

    func status(_ kind: PermissionKind) -> PermissionStatus {
        statuses[kind] ?? .notAsked
    }

    /// Reads everything again. Cheap, and never prompts.
    func refresh() {
        for kind in PermissionKind.allCases where kind != .notifications {
            let status = probe.status(kind)
            if statuses[kind] != status { statuses[kind] = status }
        }
        Task { [probe] in
            let status = await probe.notifications()
            if statuses[.notifications] != status { statuses[.notifications] = status }
        }
    }

    /// Asks macOS, or opens the right pane of System Settings when macOS
    /// won't ask again. Only from a click.
    func request(_ kind: PermissionKind) {
        let status = status(kind)
        switch kind {
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { openSettings(kind) }
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSettings(kind) }
        case .inputMonitoring where status == .notAsked:
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        case .microphone where status == .notAsked, .camera where status == .notAsked:
            Task {
                _ = await AVCaptureDevice.requestAccess(for: kind == .camera ? .video : .audio)
                refresh()
            }
        case .notifications where status == .notAsked:
            Task {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                refresh()
            }
        default:
            openSettings(kind)
        }
    }

    func openSettings(_ kind: PermissionKind) {
        if let url = kind.settingsURL { NSWorkspace.shared.open(url) }
    }
}
