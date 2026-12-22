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
    }

    let id = ToolFeatureID.bluetoothSleep

    var onlyOnBattery: Bool { didSet { options.set(onlyOnBattery, "onlyOnBattery") } }
    var turnsBackOn: Bool { didSet { options.set(turnsBackOn, "turnsBackOn") } }

    @ObservationIgnored private let system: System
    @ObservationIgnored private let options: SystemOptions
    @ObservationIgnored private var tokens: [SystemSignalToken] = []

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
    }

    private func macWillSleep() {
        guard system.isAllowed(), !onlyOnBattery || system.isOnBattery(), system.isOn() else { return }
        // Written first: a crash in between leaves Bluetooth on, not lost.
        owesRestore = turnsBackOn
        system.setOn(false)
    }

    /// Settles the debt either way: Bluetooth the user turned back on
    /// themselves cancels it.
    private func restore() {
        guard owesRestore, system.isAllowed() else { return }
        owesRestore = false
        if !system.isOn() { system.setOn(true) }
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
