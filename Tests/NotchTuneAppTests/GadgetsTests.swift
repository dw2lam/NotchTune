import Foundation
import Testing
@testable import NotchTuneApp

struct GadgetsModeMappingTests {
    @Test
    func listeningModeValuesMatchIOBluetoothAndAAP() {
        #expect(ListeningMode(rawValue: 1) == .off)
        #expect(ListeningMode(rawValue: 2) == .noiseCancellation)
        #expect(ListeningMode(rawValue: 3) == .transparency)
        #expect(ListeningMode(rawValue: 4) == .adaptive)
        // 0 is "not reported" (a disconnected device), never a mode.
        #expect(ListeningMode(rawValue: 0) == nil)
        #expect(ListeningMode(rawValue: 5) == nil)
    }

    @Test
    func airPodsPro2OfferEveryModeInControlCentersOrder() {
        let modes = ListeningMode.supported(anc: true, transparency: true, configs: 6, productID: 0x2014)
        #expect(modes == [.off, .transparency, .adaptive, .noiseCancellation])
    }

    @Test
    func adaptiveNeedsTheModelOrTheCycleBit() {
        // AirPods Pro (1st generation): no Adaptive.
        #expect(ListeningMode.supported(anc: true, transparency: true, configs: 6, productID: 0x200E)
            == [.off, .transparency, .noiseCancellation])
        // An unknown model whose press-and-hold cycle includes Adaptive.
        #expect(ListeningMode.supported(anc: true, transparency: true, configs: 0xF, productID: nil)
            == [.off, .transparency, .adaptive, .noiseCancellation])
    }

    @Test
    func headphonesWithoutNoiseControlOfferNothing() {
        #expect(ListeningMode.supported(anc: false, transparency: false, configs: nil, productID: 0x200F).isEmpty)
        // Transparency only (no ANC): Off and Transparency, never Adaptive.
        #expect(ListeningMode.supported(anc: false, transparency: true, configs: 0xF, productID: 0x2014) == [.off, .transparency])
    }

    @Test
    func spatialAudioDecodesFromTheHALProperties() {
        #expect(SpatialAudioReader.decode(enabled: 0, headTracking: 1) == .off)
        #expect(SpatialAudioReader.decode(enabled: 1, headTracking: 0) == .fixed)
        #expect(SpatialAudioReader.decode(enabled: 1, headTracking: nil) == .fixed)
        #expect(SpatialAudioReader.decode(enabled: 1, headTracking: 1) == .headTracked)
        func fourCC(_ value: UInt32) -> String {
            String(bytes: [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }, encoding: .ascii) ?? ""
        }
        #expect(fourCC(SpatialAudioReader.enabled) == "spen")
        #expect(fourCC(SpatialAudioReader.headTracking) == "htst")
        #expect(fourCC(SpatialAudioReader.available) == "spav")
    }

    @Test
    func earDetectionBytes() {
        #expect(EarState.inEar(0) == true)
        #expect(EarState.inEar(1) == false)
        #expect(EarState.inEar(2) == false)
        #expect(EarState.inEar(3) == nil)
        #expect(EarState.inEar(nil) == nil)
    }
}

struct GadgetsBatteryTests {
    @Test
    func batteryReadingsOutsideOneToAHundredMeanNotReported() {
        #expect(GadgetBattery.parse(nil) == nil)
        #expect(GadgetBattery.parse(0) == nil)
        #expect(GadgetBattery.parse(101) == nil)
        #expect(GadgetBattery.parse(255) == nil)
        #expect(GadgetBattery.parse(1) == GadgetBattery(percent: 1))
        #expect(GadgetBattery.parse(100, charging: true) == GadgetBattery(percent: 100, isCharging: true))
    }

    @Test
    func lowMeansTwentyOrLessAndNotCharging() {
        #expect(GadgetBattery(percent: 20).isLow)
        #expect(!GadgetBattery(percent: 21).isLow)
        #expect(!GadgetBattery(percent: 5, isCharging: true).isLow)
    }

    @Test
    func addressesNormalise() {
        #expect(HIDBatteryReading.normalizeAddress("00:C5:85:74:85:52") == "00-c5-85-74-85-52")
        #expect(HIDBatteryReading.normalizeAddress("00-c5-85-74-85-52") == "00-c5-85-74-85-52")
        #expect(HIDBatteryReading.normalizeAddress("00c585748552") == "00-c5-85-74-85-52")
        #expect(HIDBatteryReading.normalizeAddress("nope") == nil)
        #expect(HIDBatteryReading.normalizeAddress(nil) == nil)
    }

    @Test
    func registryEntriesNeedABatteryAndBluetooth() {
        let mouse: [String: Any] = [
            "Product": "MX Master 3S", "BatteryPercent": 64, "Transport": "Bluetooth Low Energy",
            "DeviceAddress": "F1-22-33-44-55-66", "PrimaryUsagePage": 1, "PrimaryUsage": 2,
        ]
        #expect(HIDBatteryRegistry.reading(from: mouse) == HIDBatteryReading(
            name: "MX Master 3S", address: "f1-22-33-44-55-66", kind: .mouse, battery: GadgetBattery(percent: 64)
        ))
        // The built-in keyboard has no battery; a USB device isn't Bluetooth.
        #expect(HIDBatteryRegistry.reading(from: ["Product": "Apple Internal Keyboard / Trackpad", "Transport": "FIFO"]) == nil)
        #expect(HIDBatteryRegistry.reading(from: ["Product": "USB Mouse", "BatteryPercent": 50, "Transport": "USB"]) == nil)
        let charging: [String: Any] = ["Product": "Magic Keyboard", "BatteryPercent": 40, "Transport": "Bluetooth", "IsCharging": true]
        #expect(HIDBatteryRegistry.reading(from: charging)?.battery == GadgetBattery(percent: 40, isCharging: true))
        #expect(HIDBatteryRegistry.reading(from: charging)?.kind == .keyboard)
    }

    @Test
    func chargingHintsComeFromTheBatteryCache() throws {
        let now = Date(timeIntervalSinceReferenceDate: 818_082_500)
        let data = try Self.archive([
            "1326F388-32C8-F4D0-01CD-2BCF174BA5C2": .init(
                address: "00:C5:85:74:85:52",
                left: .init(level: 1, state: 2, productID: 0x2014, lastSeen: 818_082_415),
                right: .init(level: 1, state: 3, productID: 0x2014, lastSeen: 818_082_415),
                caseBattery: .init(level: 0.19, state: 1, productID: 0x2014, lastSeen: 818_082_415)
            ),
        ])
        let hints = AirPodsChargingHints.parse(data, address: "00-c5-85-74-85-52", productID: 0x2014, now: now)
        // 2 charging, 3 charging paused (Optimised Charging), 1 not.
        #expect(hints == AirPodsChargingHints(left: true, right: true, caseCharging: false))

        // Another pair's cache entry says nothing about these.
        #expect(AirPodsChargingHints.parse(data, address: "11-22-33-44-55-66", productID: 0x2014, now: now) == nil)
        // An hour-old reading is stale.
        #expect(AirPodsChargingHints.parse(data, address: "00-c5-85-74-85-52", productID: 0x2014, now: now.addingTimeInterval(3600)) == nil)
        // Garbage isn't a crash.
        #expect(AirPodsChargingHints.parse(Data([1, 2, 3]), address: nil, productID: 0x2014, now: now) == nil)
    }

    /// The cache's shape: a keyed archive of UUID → AADeviceBatteryInfo.
    static func archive(_ infos: [String: AirPodsChargingHints.ArchivedInfo]) throws -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.setClassName("AADeviceBatteryInfo", for: ArchivedDeviceBatteryInfo.self)
        archiver.setClassName("AABattery", for: ArchivedAABattery.self)
        let root = NSMutableDictionary()
        for (key, info) in infos { root[key] = ArchivedDeviceBatteryInfo(value: info) }
        archiver.encode(root, forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()
        return archiver.encodedData
    }
}

struct GadgetsDeviceListTests {
    @Test
    func classOfDeviceNamesTheKind() {
        #expect(GadgetKind.classify(major: 0x05, minor: 0x20, name: "MX Master 3") == .mouse)
        #expect(GadgetKind.classify(major: 0x05, minor: 0x10, name: "Keychron K17 Pro") == .keyboard)
        #expect(GadgetKind.classify(major: 0x05, minor: 0x02, name: "Pro Controller") == .gamepad)
        #expect(GadgetKind.classify(major: 0x04, minor: 0x05, name: "SRS-XB100") == .speaker)
        #expect(GadgetKind.classify(major: 0x04, minor: 0x06, name: "WH-1000XM5") == .headphones)
        #expect(GadgetKind.classify(major: 0x04, minor: 0x06, name: "David’s AirPods Pro", isAppleAudio: true) == .airpods)
        #expect(GadgetKind.classify(major: 0x04, minor: 0x06, name: "AirPods Max", isAppleAudio: true) == .headphones)
        // LE devices have no class: the name decides.
        #expect(GadgetKind.classify(major: 0, minor: 0, name: "AULA SC580 Mouse") == .mouse)
        #expect(GadgetKind.classify(major: 0, minor: 0, name: "Flow84@Lofree") == .keyboard)
        #expect(GadgetKind.classify(major: 0, minor: 0, name: "Thing") == .other)
    }

    @Test
    func everyKindHasAGlyphThatShipsOnMacOS14() {
        // SF Symbols 5 (2023) or earlier; see GadgetKind.systemImage.
        let macOS14Symbols: Set<String> = [
            "airpodspro", "headphones", "hifispeaker.fill", "computermouse.fill",
            "rectangle.and.hand.point.up.left.fill", "keyboard.fill", "gamecontroller.fill",
            "iphone", "ipad", "applewatch", "laptopcomputer", "dot.radiowaves.left.and.right",
        ]
        for kind in GadgetKind.allCases {
            #expect(macOS14Symbols.contains(kind.systemImage), "\(kind)")
        }
    }

    @Test
    func theListKeepsOnlyAudioMergesHIDBatteriesAndLeavesTheAirPodsOut() {
        let connected = [
            GadgetDevice(id: "aa-aa-aa-aa-aa-aa", name: "SRS-XB100", kind: .speaker, battery: nil),
            GadgetDevice(id: "bb-bb-bb-bb-bb-bb", name: "Keychron K17 Pro", kind: .keyboard, battery: nil),
            GadgetDevice(id: "cc-cc-cc-cc-cc-cc", name: "David’s AirPods Pro", kind: .airpods, battery: nil),
            GadgetDevice(id: "dd-dd-dd-dd-dd-dd", name: "MX Master 3", kind: .mouse, battery: GadgetBattery(percent: 50)),
            GadgetDevice(id: "ff-ff-ff-ff-ff-ff", name: "David’s iPhone", kind: .phone, battery: nil),
            GadgetDevice(id: "11-11-11-11-11-11", name: "WH-1000XM5", kind: .headphones, battery: GadgetBattery(percent: 44)),
        ]
        let hid = [
            HIDBatteryReading(name: "Keychron K17 Pro", address: "bb-bb-bb-bb-bb-bb", kind: .keyboard, battery: GadgetBattery(percent: 80)),
            // LE-only: IOBluetooth didn't list it, the registry did.
            HIDBatteryReading(name: "MX Master 4", address: "ee-ee-ee-ee-ee-ee", kind: .mouse, battery: GadgetBattery(percent: 33)),
            // Matched by name when the registry has no address.
            HIDBatteryReading(name: "srs-xb100", address: nil, kind: .speaker, battery: GadgetBattery(percent: 61)),
        ]
        let list = GadgetsDeviceList.build(connected: connected, hidBatteries: hid, excluding: "cc-cc-cc-cc-cc-cc")
        // Mice, keyboards and phones aren't audio: left out, LE-only ones too.
        #expect(list.map(\.name) == ["WH-1000XM5", "SRS-XB100"])
        #expect(list.map { $0.battery?.percent } == [44, 61])
    }
}

@MainActor
struct GadgetsMonitorTests {
    private static func airPods(mode: ListeningMode = .noiseCancellation) -> AirPodsStatus {
        AirPodsStatus(
            id: "00-c5-85-74-85-52", name: "AirPods Pro", productID: 0x2014,
            left: GadgetBattery(percent: 80), right: GadgetBattery(percent: 81), caseBattery: GadgetBattery(percent: 40),
            leftInEar: true, rightInEar: true, listeningMode: mode,
            supportedModes: ListeningMode.supported(anc: true, transparency: true, configs: 6, productID: 0x2014),
            canSetListeningMode: true
        )
    }

    @Test
    func itRunsOnlyWhileAnOwnerHoldsIt() async {
        let reader = FakeGadgetsReader()
        let monitor = GadgetsMonitor(reader: reader, airPodsInterval: .milliseconds(20), batteryInterval: .milliseconds(40))
        let first = UUID()
        let second = UUID()
        monitor.start(owner: first)
        #expect(monitor.isRunning && reader.isObserving)
        // A view cross-fading in takes over; the old one stopping changes nothing.
        monitor.start(owner: second)
        monitor.stop(owner: first)
        #expect(monitor.isRunning)
        monitor.stop(owner: second)
        #expect(!monitor.isRunning && !reader.isObserving)
    }

    @Test
    func aFullRefreshFoldsInChargingSpatialAndHIDBatteries() async {
        let reader = FakeGadgetsReader()
        reader.snapshot = BluetoothSnapshot(
            airPods: Self.airPods(),
            connected: [GadgetDevice(id: "bb-bb-bb-bb-bb-bb", name: "SRS-XB100", kind: .speaker, battery: nil)]
        )
        reader.hid = [HIDBatteryReading(name: "SRS-XB100", address: "bb-bb-bb-bb-bb-bb", kind: .speaker, battery: GadgetBattery(percent: 9))]
        reader.hints = AirPodsChargingHints(left: false, right: false, caseCharging: true)
        reader.spatial = .headTracked
        let monitor = GadgetsMonitor(reader: reader)
        await monitor.refresh(full: true)
        #expect(monitor.airPods?.caseBattery == GadgetBattery(percent: 40, isCharging: true))
        #expect(monitor.airPods?.left == GadgetBattery(percent: 80, isCharging: false))
        #expect(monitor.airPods?.spatialMode == .headTracked)
        #expect(monitor.devices.first?.battery == GadgetBattery(percent: 9))
        #expect(monitor.hasLoaded)
    }

    @Test
    func pickingAModeShowsAtOnceAndHoldsUntilTheAirPodsAgree() async {
        let reader = FakeGadgetsReader()
        reader.snapshot = BluetoothSnapshot(airPods: Self.airPods(mode: .noiseCancellation))
        let monitor = GadgetsMonitor(reader: reader)
        await monitor.refresh(full: false)

        monitor.setListeningMode(.transparency)
        #expect(reader.modeWrites == [.transparency])
        #expect(monitor.airPods?.listeningMode == .transparency)
        // The AirPods haven't switched yet: the pick holds.
        await monitor.refresh(full: false)
        #expect(monitor.airPods?.listeningMode == .transparency)
        // They have.
        reader.snapshot = BluetoothSnapshot(airPods: Self.airPods(mode: .transparency))
        await monitor.refresh(full: false)
        #expect(monitor.airPods?.listeningMode == .transparency)
    }

    /// A second pair takes over between two looks: what was read or picked
    /// for the first one stays with it.
    @Test
    func anotherPairNeverShowsTheFirstOnesState() async {
        var other = Self.airPods()
        other.id = "11-22-33-44-55-66"
        let reader = FakeGadgetsReader()
        reader.snapshot = BluetoothSnapshot(airPods: Self.airPods())
        reader.hints = AirPodsChargingHints(left: true, right: true, caseCharging: true)
        reader.spatial = .headTracked
        let monitor = GadgetsMonitor(reader: reader)
        await monitor.refresh(full: true)
        monitor.setListeningMode(.transparency)

        // Swapped while a look was under way.
        monitor.apply(BluetoothSnapshot(airPods: other))
        #expect(monitor.airPods?.id == other.id)
        #expect(monitor.airPods?.caseBattery == GadgetBattery(percent: 40, isCharging: false))
        #expect(monitor.airPods?.spatialMode == nil)
        #expect(monitor.airPods?.listeningMode == .noiseCancellation)

        // The next look, quick or not, reads the new pair's own.
        reader.snapshot = BluetoothSnapshot(airPods: other)
        reader.hints = AirPodsChargingHints(left: true, right: false, caseCharging: false)
        reader.spatial = .fixed
        await monitor.refresh(full: false)
        #expect(monitor.airPods?.left?.isCharging == true)
        #expect(monitor.airPods?.caseBattery?.isCharging == false)
        #expect(monitor.airPods?.spatialMode == .fixed)

        // Once read, quick looks stay quick.
        reader.spatial = .off
        await monitor.refresh(full: false)
        #expect(monitor.airPods?.spatialMode == .fixed)
    }

    @Test
    func modesTheDeviceCantSwitchOrDoesntHaveAreIgnored() async {
        let reader = FakeGadgetsReader()
        var readOnly = Self.airPods()
        readOnly.canSetListeningMode = false
        reader.snapshot = BluetoothSnapshot(airPods: readOnly)
        let monitor = GadgetsMonitor(reader: reader)
        await monitor.refresh(full: false)
        monitor.setListeningMode(.off)
        #expect(reader.modeWrites.isEmpty)

        var noAdaptive = Self.airPods()
        noAdaptive.supportedModes = [.off, .transparency, .noiseCancellation]
        reader.snapshot = BluetoothSnapshot(airPods: noAdaptive)
        await monitor.refresh(full: false)
        monitor.setListeningMode(.adaptive)
        #expect(reader.modeWrites.isEmpty)

        // A write that fails leaves the state alone.
        reader.snapshot = BluetoothSnapshot(airPods: Self.airPods())
        reader.acceptsModeChanges = false
        await monitor.refresh(full: false)
        monitor.setListeningMode(.off)
        #expect(monitor.airPods?.listeningMode == .noiseCancellation)
    }
}

struct GadgetsTabTests {
    @Test
    func gadgetsComesBeforeToolsAndCanBeTurnedOff() {
        #expect(IslandTab.allCases.suffix(3) == [.gadgets, .tools, .dotStudio])
        #expect(IslandTab.gadgets.canBeTurnedOff)
        #expect(IslandTab.gadgets.title == "Audio")
        #expect(SettingsTab(islandTab: .gadgets) == .gadgets)
        #expect(SettingsTab.gadgets.islandTab == .gadgets)
    }

    @Test
    func existingUsersGetGadgetsAppended() {
        // Never rearranged, on the 2.3.x default: the new default.
        #expect(IslandTab.order(stored: ["agents", "music", "mirror", "system", "myspace", "reminders"]) == IslandTab.allCases)
        // Rearranged: theirs, with Gadgets last.
        let mine = ["agents", "myspace", "music", "mirror", "system"]
        #expect(IslandTab.order(stored: mine).map(\.rawValue) == ["agents", "shelf", "music", "mirror", "system", "gadgets", "tools", "dotstudio"])
        // Turned off stays off; an unknown hidden name is dropped.
        #expect(IslandTab.hidden(stored: ["gadgets", "agents", "calculator"]) == [.gadgets])
        #expect(!IslandTab.visible(order: IslandTab.allCases, hidden: [.gadgets]).contains(.gadgets))
    }
}
