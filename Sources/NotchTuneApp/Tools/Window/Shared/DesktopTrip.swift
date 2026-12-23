// Ported from Vorssaint (Services/Switcher/SpaceHop.swift, Services/Switcher/SpaceHopSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation
import os

/// Takes the user to another desktop, and looks whether they got there.
///
/// macOS follows an app to its desktop only when it's set to, and only when
/// the app has no window on this one. Where it stays put, this goes there a
/// desktop at a time with macOS's own shortcut.
@MainActor
struct DesktopTrip {
    static let log = Logger(subsystem: "app.notchtune", category: "desktops")
    /// Desktops further away than this are left alone.
    static let maxSteps = 16
    private static let look = Duration.milliseconds(30)

    let system: WindowSystem

    /// `isFollowed`: macOS may already be on its way there by itself.
    func reach(_ desktop: UInt64, isFollowed: Bool) async -> Bool {
        let start = ContinuousClock.now, pointer = system.pointer()
        var parked: CGPoint?, steps = 0
        defer {
            // Unless the user has moved it since.
            if let parked, system.pointer().distance(to: parked) < 2 { system.movePointer(pointer) }
        }
        func ended(_ hasArrived: Bool) -> Bool {
            let time = "\((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds])))"
            Self.log.notice("arrived: \(hasArrived), steps: \(steps), \(time, privacy: .public)")
            return hasArrived
        }

        if isFollowed, let row = row(with: desktop), row.current != desktop { _ = await leaves(row.current, for: desktop) }
        while !Task.isCancelled {
            guard let row = row(with: desktop) else { return ended(false) }
            if row.current == desktop { return ended(true) }
            guard steps < Self.maxSteps, let from = row.desktops.firstIndex(of: row.current),
                  let to = row.desktops.firstIndex(of: desktop)
            else { return ended(false) }
            // The shortcut goes by the display the pointer is on.
            if let frame = row.frame, !frame.contains(system.pointer()) {
                parked = CGPoint(x: frame.midX, y: frame.midY)
                system.movePointer(parked!)
            }
            guard system.stepDesktop(to > from) else { return ended(false) }
            steps += 1
            // Something else took the shortcut: don't drum on the keyboard.
            guard await leaves(row.current, for: desktop) else { return ended(false) }
        }
        return false
    }

    private func row(with desktop: UInt64) -> DesktopRow? {
        system.desktops()?.first { $0.desktops.contains(desktop) }
    }

    /// Waits until another desktop has come up. False when macOS doesn't
    /// even start on the way to one.
    private func leaves(_ current: UInt64, for desktop: UInt64) async -> Bool {
        var hasStarted = false
        // Counted, not timed, so a busy Mac gets just as many looks.
        for count in 1...60 {
            try? await Task.sleep(for: Self.look)
            guard !Task.isCancelled, let row = row(with: desktop) else { return false }
            let isSliding = row.isSliding ?? false
            if row.current != current, !isSliding { return true }
            hasStarted = hasStarted || isSliding || row.isSliding == nil
            if !hasStarted, count >= 10 { return false }
        }
        return false
    }
}
