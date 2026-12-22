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

    /// The permission's name on this macOS (it was renamed twice in 27).
    var title: String { title(era: .current) }

    func title(era: ControlPermissionEra) -> String {
        switch self {
        case .accessibility: era.permissionName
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

    /// Parts of NotchTune besides the optional features that use it.
    var builtInUses: [String] {
        switch self {
        case .accessibility: ["Jump to session"]
        case .microphone: ["Instant Mic"]
        case .camera: ["Mirror"]
        case .automation: ["Music", "Jump to session"]
        case .calendars: ["Meetings"]
        case .bluetooth: ["Audio"]
        case .inputMonitoring, .screenRecording, .audioCapture, .fullDiskAccess, .notifications: []
        }
    }

    /// The list's name in System Settings › Privacy & Security.
    func systemName(era: ControlPermissionEra = .current, macOS: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> String {
        switch self {
        case .screenRecording, .audioCapture: macOS >= 15 ? "Screen & System Audio Recording" : "Screen Recording"
        default: title(era: era)
        }
    }

    var settingsURL: URL? {
        let pane: String
        switch self {
        // On 27.3 this anchor opens System & App Protection Override; the
        // list now called Accessibility ("Privacy_AccessibilityApps") is
        // only for assistive apps Apple has designated.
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
    /// Control of chosen apps only (macOS 27.3 and later). Features work in
    /// those apps and nowhere else.
    case limited
    case denied
    case notAsked
    /// macOS has no way to tell without asking (Automation is per app,
    /// system audio is asked for at first use).
    case whenUsed

    var label: String {
        switch self {
        case .allowed: "Allowed"
        case .limited: "Chosen apps only"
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
            case .accessibility:
                switch ControlAccess.current() {
                case .all: return .allowed
                case .chosenApps: return .limited
                case .none: return .denied
                }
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
    /// The permission whose steps the user just asked to see.
    var guideShown: PermissionKind?
    /// On and allowed, yet macOS won't let them start: rare, and `remedy`
    /// puts it right.
    private(set) var stuck: Set<ToolFeatureID> = []
    /// Told of the first one, to say so where the user is looking.
    @ObservationIgnored var onStuck: @MainActor (ToolFeatureID) -> Void = { _ in }

    enum Remedy { case restart, allowAgain }
    /// Allowed since before NotchTune opened, a restart changes nothing: the
    /// permission is on record but not in effect. One given since then may
    /// only reach a new process.
    private(set) var remedy = Remedy.restart
    @ObservationIgnored private let probe: PermissionProbe
    @ObservationIgnored let era: ControlPermissionEra
    /// Whether an enabled feature needs to control every app, not just the
    /// terminals a jump goes to. Set by the host.
    @ObservationIgnored var needsAllApps: @MainActor () -> Bool = { false }
    /// The system calls behind `request`, replaceable so tests never prompt.
    @ObservationIgnored var requester: Requester = .live

    struct Requester {
        var control: @MainActor (_ allApps: Bool, _ era: ControlPermissionEra) -> Void
        var screenRecording: @MainActor () -> Void
        var inputMonitoring: @MainActor () -> Void
        var open: @MainActor (URL) -> Void
        /// These two return once the user has answered.
        var calendars: @MainActor () async -> Void = {}
        var bluetooth: @MainActor () async -> Void = {}

        static let live = Requester(
            control: { allApps, era in
                ControlAccess.request(allApps: allApps, bundleIdentifiers: ControlAccess.installedJumpTargets, era: era)
            },
            screenRecording: { _ = CGRequestScreenCaptureAccess() },
            inputMonitoring: { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) },
            open: { NSWorkspace.shared.open($0) },
            calendars: { _ = await EventKitCalendarSource().requestAccess() },
            bluetooth: { if LiveGadgetsReader.canUseBluetooth { await BluetoothRequest.run() } }
        )
    }

    init(probe: PermissionProbe = .live, era: ControlPermissionEra = .current) {
        self.probe = probe
        self.era = era
    }

    /// Whether something that needs it can work at all: allowed, or allowed
    /// for chosen apps.
    func isUsable(_ kind: PermissionKind) -> Bool {
        [.allowed, .limited].contains(status(kind))
    }

    /// The steps for it on this macOS, if it's granted in System Settings.
    func guide(for kind: PermissionKind) -> PermissionGuide? {
        PermissionGuide.guide(for: kind, era: era, needsAllApps: needsAllApps())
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

    /// Only control of other apps: read often after macOS says it changed.
    func refreshControl() {
        let status = probe.status(.accessibility)
        if statuses[.accessibility] != status { statuses[.accessibility] = status }
    }

    func setStuck(_ feature: ToolFeatureID, _ isStuck: Bool) {
        guard isStuck != stuck.contains(feature) else { return }
        let isFirst = stuck.isEmpty
        if isStuck { stuck.insert(feature) } else { stuck.remove(feature) }
        if isStuck, isFirst { onStuck(feature) }
    }

    /// As NotchTune opens, before any feature starts.
    func noteAccessAtLaunch() {
        remedy = probe.status(.accessibility) == .allowed ? .allowAgain : .restart
    }

    /// macOS says some app's permission changed: this one's, or it was asked
    /// to be.
    func controlChanged() {
        refreshControl()
        if !stuck.isEmpty || status(.accessibility) != .allowed { remedy = .restart }
    }

    /// The user is back, perhaps from System Settings with a permission;
    /// the new answer can take a moment to reach this process.
    @discardableResult
    func refreshAfterReturning() -> Task<Void, Never> {
        refresh()
        return Task {
            try? await Task.sleep(for: .milliseconds(500))
            refresh()
        }
    }

    /// Asks macOS. Only from a click.
    ///
    /// The ones granted in System Settings (control of other apps, screen
    /// recording, input monitoring, Full Disk Access) can't be relied on to
    /// prompt: macOS 27.3 offers only temporary access from a prompt, or
    /// none. So the request is made, which lists NotchTune in System
    /// Settings, and the steps are shown (`guideShown`) with a button that
    /// opens the right pane. That holds on every macOS since 14.
    func request(_ kind: PermissionKind) {
        let status = status(kind)
        switch kind {
        case .accessibility:
            requester.control(needsAllApps(), era)
            guideShown = kind
        case .screenRecording:
            requester.screenRecording()
            guideShown = kind
        case .inputMonitoring:
            requester.inputMonitoring()
            guideShown = kind
        case .fullDiskAccess:
            guideShown = kind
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
        // Not in System Settings' lists until NotchTune has asked.
        case .calendars where status == .notAsked:
            Task {
                await requester.calendars()
                refresh()
            }
        case .bluetooth where status == .notAsked:
            Task {
                await requester.bluetooth()
                refresh()
            }
        default:
            openSettings(kind)
        }
    }

    func openSettings(_ kind: PermissionKind) {
        if let url = kind.settingsURL { requester.open(url) }
    }
}

/// Making a Bluetooth manager is what asks. It reports back once there's an
/// answer, and is let go then.
@MainActor
private final class BluetoothRequest: NSObject, @preconcurrency CBCentralManagerDelegate {
    private static var current: BluetoothRequest?
    private var manager: CBCentralManager?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    static func run() async {
        let request = current ?? BluetoothRequest()
        current = request
        await withCheckedContinuation { waiting in
            request.waiting.append(waiting)
            if request.manager == nil {
                request.manager = CBCentralManager(
                    delegate: request, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false]
                )
            }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard CBManager.authorization != .notDetermined else { return }
        waiting.forEach { $0.resume() }
        waiting = []
        Self.current = nil
    }
}
