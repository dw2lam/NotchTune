// Ported from Vorssaint (Sources/Vorssaint/Services/Bluetooth), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreBluetooth
import IOKit.ps
import SwiftUI

/// Turns Bluetooth off while the Mac sleeps, so a closed laptop in a bag
/// doesn't grab the headphones. Only ever puts back what it took: Bluetooth
/// that was already off stays off. The debt is saved, so a Mac shut down in
/// its sleep gets its Bluetooth back at the next launch.
@MainActor
@Observable
final class BluetoothSleepModule: ToolModule {
    @MainActor
    struct System {
        var isSupported: @MainActor () -> Bool = { BluetoothPower.isSupported }
        /// Without Bluetooth access macOS would ask the moment we look.
        var isAllowed: @MainActor () -> Bool = { CBManager.authorization == .allowedAlways }
        var isOn: @MainActor () -> Bool = { BluetoothPower.isOn }
        var setOn: @MainActor (Bool) -> Void = { BluetoothPower.set($0) }
        var isOnBattery: @MainActor () -> Bool = {
            let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
            return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSBatteryPowerValue
        }
        var willSleep: SystemSignal = SystemSignals.willSleep
        var didWake: SystemSignal = SystemSignals.didWake
        /// The controller takes a moment to turn on or off.
        var confirmAfter: Duration = .seconds(2)
    }

    let id = ToolFeatureID.bluetoothSleep

    var onlyOnBattery: Bool { didSet { options.set(onlyOnBattery, "onlyOnBattery") } }
    var turnsBackOn: Bool { didSet { options.set(turnsBackOn, "turnsBackOn") } }

    @ObservationIgnored private let system: System
    @ObservationIgnored private let options: SystemOptions
    @ObservationIgnored private var tokens: [SystemSignalToken] = []
    @ObservationIgnored private var confirmTask: Task<Void, Never>?

    init(_ context: ToolContext, system: System? = nil) {
        self.system = system ?? System()
        let options = SystemOptions(.bluetoothSleep, in: context.defaults)
        self.options = options
        onlyOnBattery = options.bool("onlyOnBattery", default: false)
        turnsBackOn = options.bool("turnsBackOn", default: true)
    }

    var unavailableReason: String? {
        system.isSupported() ? nil : "This Mac's Bluetooth can't be switched by an app."
    }

    private(set) var owesRestore: Bool {
        get { options.bool("owed", default: false) }
        set { options.set(newValue, "owed") }
    }

    func start() {
        guard tokens.isEmpty else { return }
        restore()
        tokens = [
            system.willSleep { [weak self] in self?.macWillSleep() },
            system.didWake { [weak self] in self?.restore() },
        ]
    }

    func stop() {
        tokens.forEach { $0.cancel() }
        tokens = []
        restore()
        // Nobody is left to look again later.
        confirmTask?.cancel()
        settle()
    }

    private func macWillSleep() {
        confirmTask?.cancel()
        guard system.isAllowed(), !onlyOnBattery || system.isOnBattery(), system.isOn() else { return }
        // Written first: a crash in between leaves Bluetooth on, not lost.
        owesRestore = turnsBackOn
        system.setOn(false)
    }

    /// After a short sleep Bluetooth may still be on its way off, and say it's
    /// on. So it's turned on whatever it says, and looked at once more before
    /// the debt is forgotten.
    private func restore() {
        guard owesRestore, system.isAllowed() else { return }
        system.setOn(true)
        confirmTask?.cancel()
        confirmTask = Task { [weak self, delay = system.confirmAfter] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { self?.settle() }
        }
    }

    private func settle() {
        guard owesRestore, system.isAllowed() else { return }
        if !system.isOn() { system.setOn(true) }
        owesRestore = false
    }

    var settingsView: AnyView? { AnyView(BluetoothSleepSettings(module: self)) }
}

private struct BluetoothSleepSettings: View {
    @Bindable var module: BluetoothSleepModule

    var body: some View {
        SettingsToggleRow("Only on battery", subtitle: "Leave Bluetooth on when your Mac sleeps plugged in.", isOn: $module.onlyOnBattery)
        SettingsRowDivider()
        SettingsToggleRow("Turn back on at wake", subtitle: "Only if it was on before.", isOn: $module.turnsBackOn)
        SettingsRowDivider()
        SettingsFooterText("A Bluetooth keyboard or mouse can't wake your Mac while Bluetooth is off.")
            .padding(.vertical, 10)
    }
}

/// The controller's own switch, the pair the menu bar uses. Private, so
/// looked up at run time.
private enum BluetoothPower {
    typealias Get = @convention(c) () -> Int32
    typealias Set = @convention(c) (Int32) -> Void

    private static let functions: (get: Get, set: Set)? = {
        guard let handle = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY),
              let get = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState"),
              let set = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState") else { return nil }
        return (unsafeBitCast(get, to: Get.self), unsafeBitCast(set, to: Set.self))
    }()

    static var isSupported: Bool { functions != nil }
    static var isOn: Bool { functions.map { $0.get() != 0 } ?? false }
    static func set(_ on: Bool) { functions?.set(on ? 1 : 0) }
}
