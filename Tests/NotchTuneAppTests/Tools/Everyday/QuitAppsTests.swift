// Rules ported from Vorssaint (Tests/QuickTogglesQuitAllTests.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct QuitAppsTests {
    private static let own = "app.notchtune.test"

    /// Apps that exist only here.
    @MainActor
    final class Rig {
        var apps: [QuitApp] = [
            QuitApp(pid: 10, bundleID: "com.apple.TextEdit", name: "TextEdit", bundlePath: "/Applications/TextEdit.app"),
            QuitApp(pid: 11, bundleID: "com.apple.Safari", name: "Safari", bundlePath: "/Applications/Safari.app"),
            QuitApp(pid: 12, bundleID: "com.apple.Notes", name: "Notes", bundlePath: "/Applications/Notes.app"),
            QuitApp(pid: 13, bundleID: QuitAppsRules.finder, name: "Finder"),
            QuitApp(pid: 14, bundleID: "com.example.agent", name: "Agent", isRegular: false),
            QuitApp(pid: 15, bundleID: own, name: "NotchTune"),
        ]
        var front: Int32? = 10
        var asked: [Int32] = [], forced: [Int32] = []
        /// These show a question instead of closing.
        var stubborn: Set<Int32> = []
        var changed: (@MainActor () -> Void)?
        var icon: @MainActor (Int32) -> NSImage? = { _ in nil }
        private(set) var store: QuitAppsStore!

        init(_ defaults: UserDefaults) {
            store = QuitAppsStore(defaults: defaults, system: system, patience: .milliseconds(30))
        }

        private func close(_ pid: Int32) {
            apps.removeAll { $0.pid == pid }
            changed?()
        }

        /// Holds on to the rig: a wait for an app can outlast its test.
        var system: QuitAppsSystem {
            QuitAppsSystem(
                ownBundleID: own, apps: { [self] in apps }, icon: { [self] in icon($0) },
                frontPID: { [self] in front },
                memory: { apps in apps.mapValues { UInt64($0.count) * 9_000_000 } },
                quit: { [self] pid in
                    asked.append(pid)
                    if !stubborn.contains(pid) { close(pid) }
                    return true
                },
                forceQuit: { [self] pid in
                    forced.append(pid)
                    close(pid)
                    return true
                },
                observe: { [self] in
                    changed = $0
                    return { self.changed = nil }
                }
            )
        }
    }

    func withRig(_ body: @MainActor (Rig, UserDefaults) async throws -> Void) async throws {
        let name = "notchtune.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(name))!
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        try await body(Rig(defaults), defaults)
    }

    @Test
    func finderPhoneAndNotchTuneAreNeverQuitTogether() {
        let phone = QuitApp(pid: 20, bundleID: QuitAppsRules.phone, name: "Phone")
        let finder = QuitApp(pid: 21, bundleID: QuitAppsRules.finder, name: "Finder")
        let own = QuitApp(pid: 22, bundleID: Self.own, name: "NotchTune")
        let other = QuitApp(pid: 23, bundleID: "com.example.a", name: "A")
        let gone = QuitApp(pid: 24, bundleID: "com.example.b", name: "B", isTerminated: true)
        let nameless = QuitApp(pid: 25, bundleID: nil, name: "?")
        let all = [phone, finder, own, other, gone, nameless]
        #expect(QuitAppsRules.targets(all, kept: [], own: Self.own) == [23])
        #expect(all.filter { QuitAppsRules.lists($0, own: Self.own) }.map(\.pid) == [20, 23], "Phone can be quit by hand")
        #expect(QuitAppsRules.targets(all, kept: ["com.example.a"], own: Self.own).isEmpty)
        #expect(QuitAppsRules.targets(all, kept: [], own: Self.own, keeping: 23).isEmpty)
        #expect(QuitAppsRules.sanitizedKept([" a ", "a", "", QuitAppsRules.finder, Self.own], own: Self.own) == ["a"])
    }

    @Test
    func helpersCountTowardTheirApp() {
        let apps: [Int32: String] = [1: "/A/Chrome.app", 2: "/A/Xcode.app", 3: "/A/Xcode.app/Contents/Simulator.app", 4: "/A/Chrome.app"]
        let memory = QuitAppsRules.memory(of: apps, samples: [
            (1, "/A/Chrome.app/Contents/MacOS/Chrome", 100),
            (4, "/A/Chrome.app/Contents/MacOS/Chrome", 7),
            (50, "/A/Xcode.app/Contents/Simulator.app/Contents/MacOS/helper", 5),
            (51, "/A/Xcode.app/Contents/helper", 3),
            (52, "/usr/bin/ssh", 1000), (53, nil, 1000), (54, "/A/Xcode.app.old/x", 1000),
        ])
        #expect(memory[1]! + memory[4]! == 107 && memory[2] == 3 && memory[3] == 5 && memory.count == 4)
    }

    @Test
    func quitAllAsksFirstAndSparesTheKept() async throws {
        try await withRig { rig, defaults in
            rig.store.appear()
            #expect(rig.store.apps.map(\.pid) == [10, 11, 12])
            rig.store.setKept(true, "com.apple.Safari")
            rig.store.ask(.all)
            #expect(rig.asked.isEmpty)
            rig.store.dismissQuestion()
            rig.store.answer()
            #expect(rig.asked.isEmpty, "nothing without a yes")
            rig.store.ask(.allButFront)
            rig.store.answer()
            #expect(rig.asked == [12])
            rig.store.ask(.all)
            rig.store.answer()
            #expect(rig.asked == [12, 10] && rig.forced.isEmpty)
            rig.store.quit(11)
            #expect(rig.asked == [12, 10, 11], "a kept app still quits by hand")
            #expect(QuitAppsStore(defaults: defaults, system: rig.system).kept == ["com.apple.Safari"])
            rig.store.disappear()
        }
    }

    @Test
    func aStubbornAppOffersForceQuitBehindAQuestion() async throws {
        try await withRig { rig, _ in
            rig.store.appear()
            rig.stubborn = [10]
            rig.store.quit(10)
            #expect(rig.store.quitting == [10])
            rig.store.quit(10)
            #expect(rig.asked == [10], "one click, one request")
            await settleTasks { rig.store.stuck == [10] }
            #expect(rig.store.stuck == [10] && rig.store.quitting.isEmpty)
            rig.store.ask(.force(10))
            #expect(rig.forced.isEmpty)
            rig.store.answer()
            #expect(rig.forced == [10])
            #expect(!rig.store.apps.contains { $0.pid == 10 })
            rig.store.ask(.force(999))
            rig.store.answer()
            #expect(rig.forced == [10])
            rig.store.disappear()
        }
    }

    @Test
    func watchesOnlyWhileOnScreen() async throws {
        try await withRig { rig, _ in
            #expect(rig.changed == nil)
            rig.store.appear()
            #expect(rig.changed != nil)
            await settleTasks { !rig.store.memory.isEmpty }
            rig.store.order = .memory
            #expect(rig.store.sorted.first?.name == "TextEdit")
            rig.store.disappear()
            #expect(rig.changed == nil)
        }
    }

    @Test
    func renders() async throws {
        try await withRig { rig, defaults in
            let names = ["Safari", "Notes", "Xcode", "Mail", "Music", "Calendar", "TextEdit", "Preview", "Terminal"]
            rig.apps = names.enumerated().map { index, name in
                QuitApp(pid: Int32(index + 1), bundleID: "com.apple.\(name)", name: name, bundlePath: "/Applications/\(name).app")
            }
            rig.front = 1
            rig.stubborn = [4]
            rig.store.setKept(true, "com.apple.Music")
            rig.store.appear()
            await rig.store.measure()
            @MainActor func render(_ name: String) throws {
                // Offscreen views never "appear", so the store stays as set up.
                try renderForReview(QuitAppsCard(store: rig.store, isLive: true), name: "quit-\(name)")
            }
            let list = try renderToolView(QuitAppsCard(store: rig.store, isLive: true), name: "quit-list")
            #expect(list.height > 5 * 30)
            rig.store.appear()
            rig.store.quit(4)
            await settleTasks { rig.store.stuck == [4] }
            rig.store.ask(.all)
            try render("asks")
            try renderForReview(QuitAppsSettings(store: rig.store, defaults: defaults) {}, name: "quit-settings", width: 560)
            rig.store.disappear()
        }
    }
}
