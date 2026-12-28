// Ported from Vorssaint (Services/Audio/MixerRoutingSupport.swift and AppVolumeMixer.swift,
// Services/ResponsibleProcess.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import CoreAudio
import Darwin

/// Why an app is listed but can't be adjusted.
enum MixerProtection: Equatable, Sendable {
    /// Its sound would leak into a screen it shares. Can be allowed.
    case call
    case appleCalls
    /// Zoom breaks when its sound is taken.
    case zoom
    /// Music software owns its output, clock and delay.
    case proAudio
}

/// One app in the mixer, with all of its audio processes.
struct MixerApp: Identifiable, Equatable, Sendable {
    /// What its settings are saved under: the bundle identifier, or the name
    /// of an app that has none.
    let id: String
    var name: String
    var pid: pid_t
    var objects: [AudioObjectID] = []
    var isPlaying = false
    var protection: MixerProtection?
    var outputWidths: [Int] = []
}

/// Looks processes up; replaced in tests.
struct MixerDirectory: Sendable {
    struct App: Equatable, Sendable {
        var name: String
        var bundleID: String?
        /// In the Dock, as opposed to a menu bar app.
        var isRegular = true
    }

    var app: @Sendable (pid_t) -> App?
    /// The process macOS holds responsible for another.
    var responsible: @Sendable (pid_t) -> pid_t
    var parent: @Sendable (pid_t) -> pid_t

    static let live = MixerDirectory(
        app: { pid in
            guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited,
                  let name = app.localizedName, !name.isEmpty else { return nil }
            return App(name: name, bundleID: app.bundleIdentifier, isRegular: app.activationPolicy == .regular)
        },
        responsible: { pid in
            let owner = responsibleFunction?(pid) ?? pid
            return owner > 0 ? owner : pid
        },
        parent: { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : 0
        }
    )

    /// Exported by libsystem and used by Activity Monitor for the same
    /// grouping; without it helpers are found through their parents.
    private static let responsibleFunction: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
}

enum MixerLogic {
    // MARK: Levels

    /// The gain a slider position plays at. Loudness is heard in ratios, so
    /// a position used as the gain would keep nearly all of its audible
    /// range in the bottom fifth. Squared, 50% is -12 dB and 200% is +12 dB.
    static func gain(_ volume: Double) -> Float {
        guard volume.isFinite, volume <= 2 else { return 1 }
        let level = max(volume, 0)
        return Float(level * level)
    }

    static func isUnity(_ volume: Double) -> Bool { abs(volume * volume - 1) < 0.005 }

    /// Dragging near 100% lands on it, so letting an app go back to normal
    /// doesn't take a steady hand.
    static func snapped(_ volume: Double, maximum: Double) -> Double {
        guard volume.isFinite else { return 1 }
        return abs(volume - 1) < 0.025 * maximum ? 1 : min(max(volume, 0), maximum)
    }

    /// 100 only for an app that is left alone.
    static func percent(_ volume: Double) -> Int {
        guard volume.isFinite else { return 0 }
        let rounded = Int((min(max(volume, 0), 2) * 100).rounded())
        guard rounded == 100, !isUnity(volume) else { return rounded }
        return volume < 1 ? 99 : 101
    }

    /// The system's stereo mixdown divides an app's level by the channel
    /// pairs of the output it plays to (FB13479345): on a TV with eight
    /// channels it arrives at a quarter. This gives it back. With several
    /// outputs the smallest correction wins, so none gets louder than it was.
    static func compensation(outputWidths: [Int]) -> Float {
        guard let narrowest = outputWidths.filter({ $0 > 0 }).min() else { return 1 }
        return min(max(Float(narrowest) / 2, 1), 4)
    }

    /// Channels of the stream that holds a device's stereo pair.
    static func stereoStreamWidth(_ streams: [Int], leftChannel: Int) -> Int {
        var first = 0
        for channels in streams where channels > 0 {
            if leftChannel >= first, leftChannel < first + channels { return channels }
            first += channels
        }
        return streams.first { $0 > 0 } ?? 2
    }

    // MARK: Apps

    /// The app a process plays for: itself if it is one, else the app
    /// responsible for it, else the one that started it (some browsers
    /// detach their helpers). A menu bar app counts when no Dock app does.
    static func owner(of pid: pid_t, in directory: MixerDirectory) -> (pid: pid_t, app: MixerDirectory.App)? {
        let responsible = directory.responsible(pid)
        var chain = [pid, responsible]
        for start in [responsible, pid] {
            var current = start
            for _ in 0..<6 {
                current = directory.parent(current)
                guard current > 1 else { break }
                chain.append(current)
            }
            if responsible == pid { break }
        }
        var menuBarApp: (pid: pid_t, app: MixerDirectory.App)?
        for candidate in chain where candidate > 0 {
            guard let app = directory.app(candidate) else { continue }
            if app.isRegular { return (candidate, app) }
            // Apple's own agents (Siri, Control Center) aren't apps to adjust.
            if menuBarApp == nil, let bundleID = app.bundleID, !bundleID.hasPrefix("com.apple.") {
                menuBarApp = (candidate, app)
            }
        }
        return menuBarApp
    }

    static let appleCallsID = "com.apple.avconferenced"

    /// Every app with an audio connection, playing or not.
    static func apps(_ processes: [AudioProcess], in directory: MixerDirectory, ownPid: pid_t) -> [MixerApp] {
        var apps: [String: MixerApp] = [:]
        for process in processes where process.pid != ownPid {
            // Core Audio reports call output under a launchd service with no
            // regular app ancestor. It can also carry relayed iPhone calls.
            let isService = process.bundleID == appleCallsID
            let owner = isService ? nil : Self.owner(of: process.pid, in: directory)
            if isService || owner?.app.bundleID == "com.apple.FaceTime" {
                var calls = apps[appleCallsID] ?? MixerApp(
                    id: appleCallsID, name: "FaceTime & Calls", pid: process.pid, protection: .appleCalls)
                if let owner { calls.pid = owner.pid }
                calls.objects.append(process.object)
                calls.isPlaying = calls.isPlaying || process.isPlaying
                calls.outputWidths += process.outputWidths
                apps[appleCallsID] = calls
                continue
            }
            guard let owner, owner.pid != ownPid else { continue }
            let bundleID = owner.app.bundleID ?? (owner.pid == process.pid ? process.bundleID : nil)
            guard let id = savedID(bundleID) ?? savedID(owner.app.name) else { continue }
            var app = apps[id] ?? MixerApp(
                id: id, name: owner.app.name, pid: owner.pid, protection: protection(bundleID: bundleID, name: owner.app.name))
            app.objects.append(process.object)
            if process.isPlaying { app.isPlaying = true }
            app.outputWidths += process.outputWidths
            apps[id] = app
        }
        return apps.values.map { app in
            var app = app
            app.objects.sort()
            return app
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private static func savedID(_ raw: String?) -> String? {
        guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty, id.count <= 512 else { return nil }
        return id
    }

    private static let callApps = [
        "com.hnc.discord", "com.hnc.discordptb", "com.hnc.discordcanary", "com.hnc.discorddevelopment",
        "com.microsoft.teams", "com.microsoft.teams2",
    ]
    private static let proAudioPrefixes = [
        "com.apple.logic", "com.apple.garageband", "com.apple.mainstage", "com.ableton.", "com.avid.", "com.cockos.reaper",
        "com.steinberg.", "com.presonus.", "com.fender.studioapp", "com.bitwig.", "com.image-line.", "com.motu.",
    ]

    static func protection(bundleID: String?, name: String) -> MixerProtection? {
        let bundleID = (bundleID ?? "").lowercased()
        if bundleID.hasPrefix("us.zoom.") || ["zoom", "zoom.us", "zoom workplace"].contains(name.lowercased()) { return .zoom }
        if proAudioPrefixes.contains(where: bundleID.hasPrefix) { return .proAudio }
        if callApps.contains(where: { bundleID == $0 || bundleID.hasPrefix($0 + ".") }) { return .call }
        return nil
    }
}

/// Which apps are pinned, and the order the user gave them. Apps that aren't
/// running keep their place.
struct MixerArrangement: Codable, Equatable, Sendable {
    private(set) var order: [String] = []
    private(set) var pinned: [String] = []

    init() {}

    init(data: Data?) {
        guard let data, let saved = try? JSONDecoder().decode(Self.self, from: data) else { return }
        order = Self.unique(saved.order)
        pinned = Self.unique(saved.pinned)
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    func isPinned(_ id: String) -> Bool { pinned.contains(id) }

    func sorted(_ apps: [MixerApp]) -> [MixerApp] {
        let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        return apps.enumerated().sorted { a, b in
            if isPinned(a.element.id) != isPinned(b.element.id) { return isPinned(a.element.id) }
            let left = ranks[a.element.id] ?? .max, right = ranks[b.element.id] ?? .max
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)
    }

    mutating func togglePin(_ id: String) {
        if isPinned(id) { pinned.removeAll { $0 == id } } else { pinned.append(id) }
    }

    /// Whether `id` has somewhere to go `offset` places along the list as
    /// shown. Pinned apps move among themselves.
    func canMove(_ id: String, by offset: Int, shown: [String]) -> Bool {
        let group = shown.filter { isPinned($0) == isPinned(id) }
        return group.firstIndex(of: id).map { group.indices.contains($0 + offset) } ?? false
    }

    mutating func move(_ id: String, by offset: Int, shown: [String]) {
        guard canMove(id, by: offset, shown: shown) else { return }
        var group = Self.unique(shown.filter { isPinned($0) == isPinned(id) })
        guard let index = group.firstIndex(of: id) else { return }
        group.swapAt(index, index + offset)
        // Only the slots of apps in this group change hands.
        let moving = Set(group)
        var next = group.makeIterator()
        order = Self.unique(order + shown).map { moving.contains($0) ? next.next() ?? $0 : $0 }
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
