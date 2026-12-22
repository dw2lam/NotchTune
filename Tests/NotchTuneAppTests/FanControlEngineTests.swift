import Foundation
import Testing
import NotchTuneFanKit

/// The SMC encodings and the per-Mac write sequences, against a fake SMC.
struct SMCCodecTests {
    @Test
    func fltIsALittleEndianFloat() {
        // What Mac17,9 really reports for F0Mn / F0Tg (2317 / 2317) and F0Mx.
        #expect(SMCCodec.decode(type: "flt ", bytes: [0, 208, 16, 69]) == 2317)
        #expect(SMCCodec.decode(type: "flt ", bytes: [0, 144, 244, 69]) == 7826)
        #expect(SMCCodec.encode(2317, type: "flt ", size: 4) == [0, 208, 16, 69])
        #expect(SMCCodec.encode(7826, type: "flt ", size: 4) == [0, 144, 244, 69])
    }

    @Test
    func fpe2IsBigEndianFourteenTwo() {
        // 2000 rpm = 8000 quarter steps = 0x1F40 (smcFanControl's and
        // exelban/stats' encoding).
        #expect(SMCCodec.encode(2000, type: "fpe2", size: 2) == [0x1F, 0x40])
        #expect(SMCCodec.decode(type: "fpe2", bytes: [0x1F, 0x40]) == 2000)
        #expect(SMCCodec.encode(6200, type: "fpe2", size: 2) == [0x60, 0xE0])
        #expect(SMCCodec.encode(1200.25, type: "fpe2", size: 2) == [0x12, 0xC1])
        #expect(SMCCodec.decode(type: "fpe2", bytes: [0x12, 0xC1]) == 1200.25)
        // Out of range or negative can't be written.
        #expect(SMCCodec.encode(-1, type: "fpe2", size: 2) == nil)
        #expect(SMCCodec.encode(20_000, type: "fpe2", size: 2) == nil)
    }

    @Test
    func integersAreBigEndianAndPaddedToTheKey() {
        #expect(SMCCodec.encode(1, type: "ui8 ", size: 1) == [1])
        #expect(SMCCodec.encode(3, type: "ui16", size: 2) == [0, 3])
        #expect(SMCCodec.encode(0x0102_0304, type: "ui32", size: 4) == [1, 2, 3, 4])
        #expect(SMCCodec.encode(1, type: "ui8 ", size: 2) == [1, 0])
        #expect(SMCCodec.encode(256, type: "ui8 ", size: 1) == nil)
        #expect(SMCCodec.encode(1, type: "ch8*", size: 1) == nil)
        #expect(SMCCodec.encode(.nan, type: "flt ", size: 4) == nil)
    }

    @Test
    func keysAreFourCharacterCodes() {
        #expect(SMCCodec.fourCharCode("F0Ac") == 0x4630_4163)
        #expect(SMCCodec.fourCharString(0x666C_7420) == "flt ")
        #expect(SMCCodec.fourCharCode("FS! ") == 0x4653_2120)
    }
}

struct FanProbeTests {
    @Test
    func m5UsesTheLowercaseModeKeyWithoutUnlock() {
        let profile = FanControlEngine.probe(FakeSMC.appleSilicon(lowercaseMode: true))
        #expect(profile == FanHardwareProfile(fanCount: 2, strategy: .modeKey, modeKeyFormat: "F%dmd", needsUnlock: false))
    }

    @Test
    func m1ToM4UseTheUppercaseModeKeyAndM3M4ProMaxNeedFtst() {
        let m1 = FanControlEngine.probe(FakeSMC.appleSilicon(lowercaseMode: false))
        #expect(m1.modeKeyFormat == "F%dMd")
        #expect(!m1.needsUnlock)
        let m4Max = FanControlEngine.probe(FakeSMC.appleSilicon(lowercaseMode: false, ftst: true))
        #expect(m4Max.strategy == .modeKey)
        #expect(m4Max.needsUnlock)
    }

    @Test
    func intelUsesTheForceBitmaskAndTheOldestTheFloor() {
        #expect(FanControlEngine.probe(FakeSMC.intel()).strategy == .forceBitmask)
        #expect(FanControlEngine.probe(FakeSMC.intelFloorOnly()).strategy == .minimumFloor)
    }

    @Test
    func aT2MacWithBothSchemesUsesItsModeKey() {
        let smc = FakeSMC.intel()
        smc.set("F0Md", type: "ui8 ", size: 1, value: 0)
        smc.set("F1Md", type: "ui8 ", size: 1, value: 0)
        #expect(FanControlEngine.probe(smc).strategy == .modeKey)
    }

    /// At the helper's start, when a crash may have left a fan forced.
    @Test(arguments: ["FNum", "F0Md", "F0Tg", "Ftst"])
    func aKeyThatDidntAnswerIsAskedAgainBeforeTheSchemeIsSettled(key: String) {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        smc.set("F0Md", type: "ui8 ", size: 1, value: 1)
        smc.failRead = { $0 == key ? .io(-1) : nil }
        smc.failKeyInfo = smc.failRead
        let clock = FakeClock()
        clock.onSleep = {
            smc.failRead = nil
            smc.failKeyInfo = nil
        }
        let engine = FanControlEngine.testing(smc, clock: clock)
        #expect(engine.resetAll().isEmpty)
        #expect(engine.profile == FanHardwareProfile(fanCount: 2, strategy: .modeKey, modeKeyFormat: "F%dMd", needsUnlock: true))
        #expect(smc.value("F0Md") == 0)
        #expect(clock.sleeps == 1)
    }

    @Test
    func fanlessAndLockedMacsCantBeControlled() {
        let fanless = FakeSMC()
        fanless.set("FNum", type: "ui8 ", size: 1, value: 0)
        #expect(FanControlEngine.probe(fanless).strategy == .fanless)
        #expect(FanControlEngine.probe(FakeSMC()).strategy == .fanless)

        let locked = FakeSMC.intelFloorOnly()
        locked.set("F0Mn", type: "fpe2", size: 2, value: 1500, writable: false)
        #expect(FanControlEngine.probe(locked).strategy == .unsupported)
        #expect(!FanControlEngine.probe(locked).strategy.canControl)
    }
}

struct FanWriteSequenceTests {
    @Test
    func m5WritesModeThenTargetAndReadsBack() throws {
        let smc = FakeSMC.appleSilicon()
        let engine = FanControlEngine.testing(smc)
        let applied = try engine.setTarget(fan: 0, rpm: 5000)
        #expect(applied == 5000)
        #expect(smc.writes.map(\.key) == ["F0md", "F0Tg"])
        #expect(smc.value("F0md") == 1)
        #expect(smc.value("F0Tg") == 5000)
        #expect(engine.snapshot().fans[0].isManual)
        #expect(engine.snapshot().fans[1].isManual == false)
    }

    @Test
    func targetsAreClampedToTheFansOwnRangeAndNeverZero() throws {
        let smc = FakeSMC.appleSilicon()
        let engine = FanControlEngine.testing(smc)
        #expect(try engine.setTarget(fan: 0, rpm: 0) == 2317)
        #expect(try engine.setTarget(fan: 0, rpm: 100) == 2317)
        #expect(try engine.setTarget(fan: 0, rpm: 99_999) == 7826)
        #expect(try engine.setTarget(fan: 1, rpm: .infinity) == 7826)
        #expect(!smc.writes(to: "F0Tg").contains(0))
        #expect(FanControlMath.clampTarget(3000, minRPM: 0, maxRPM: 6000) == nil)
        #expect(FanControlMath.clampTarget(3000, minRPM: 2000, maxRPM: 2000) == nil)
    }

    @Test
    func m4MaxUnlocksWithFtstAndRetriesTheModeEvery100ms() throws {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        smc.modeWritesIgnoredAfterUnlock = 50 // 5 s, like a first unlock
        let clock = FakeClock()
        let engine = FanControlEngine.testing(smc, clock: clock)
        try engine.setManual(fan: 0)
        #expect(smc.writes.first?.key == "Ftst")
        #expect(smc.value("Ftst") == 1)
        #expect(smc.value("F0Md") == 1)
        #expect(clock.sleeps == 50)

        // The second fan goes straight through (already unlocked).
        try engine.setManual(fan: 1)
        #expect(smc.writes(to: "Ftst") == [1])

        // Ftst goes back to 0 only when the LAST manual fan returns.
        try engine.setAutomatic(fan: 0)
        #expect(smc.value("Ftst") == 1)
        try engine.setAutomatic(fan: 1)
        #expect(smc.value("Ftst") == 0)
        #expect(smc.value("F0Md") == 0)
        #expect(smc.value("F1Md") == 0)
    }

    /// Sleep can take the unlock along with the fans.
    @Test
    func anUnlockTheMacDroppedIsAskedForAgain() throws {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        let engine = FanControlEngine.testing(smc)
        try engine.setTarget(fan: 0, rpm: 3000)
        smc.set("Ftst", type: "ui8 ", size: 1, value: 0)
        smc.set("F0Md", type: "ui8 ", size: 1, value: 3)
        try engine.setTarget(fan: 0, rpm: 3000)
        #expect(smc.value("F0Md") == 1)
        #expect(engine.resetAll().isEmpty)
        #expect(smc.value("Ftst") == 0)
    }

    @Test
    func anUnlockThatNeverTakesTimesOutAfter10sAndRelocks() {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        smc.modeWritesIgnoredAfterUnlock = .max
        let clock = FakeClock()
        let engine = FanControlEngine.testing(smc, clock: clock)
        #expect(throws: FanControlError.unlockTimedOut(fan: 0)) { try engine.setManual(fan: 0) }
        #expect((99...101).contains(clock.sleeps)) // 10 s of 100 ms tries
        #expect(smc.value("Ftst") == 0)
        #expect(engine.manualFans.isEmpty)
    }

    @Test
    func withoutRootTheWriteFailsCleanlyAndNothingIsLeftUnlocked() {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        smc.failWrite = { _ in .io(SMCError.notPermittedCode) }
        let engine = FanControlEngine.testing(smc)
        do {
            try engine.setTarget(fan: 0, rpm: 4000)
            Issue.record("expected a failure")
        } catch {
            #expect(error.isNotPrivileged)
        }
        #expect(smc.writes.isEmpty)
        #expect(engine.manualFans.isEmpty)
        #expect(SMCError.io(SMCError.notPrivilegedCode).isNotPrivileged)
    }

    @Test
    func aDroppedTargetWriteIsReportedFromTheReadBack() {
        let smc = FakeSMC.appleSilicon()
        let engine = FanControlEngine.testing(smc)
        // The mode sticks, the target "succeeds" but doesn't land.
        smc.failWrite = { key in key == "F0Tg" ? .smc(SMCError.mayStillApply) : nil }
        #expect(throws: FanControlError.targetNotApplied(fan: 0, wrote: 4000, readBack: 2317)) {
            try engine.setTarget(fan: 0, rpm: 4000)
        }
    }

    @Test
    func aModeTheSystemTookBackIsRetakenBeforeTheTarget() throws {
        let smc = FakeSMC.appleSilicon()
        let engine = FanControlEngine.testing(smc)
        try engine.setTarget(fan: 0, rpm: 4000)
        // Sleep, or thermalmonitord: mode 3.
        smc.set("F0md", type: "ui8 ", size: 1, value: 3)
        try engine.setTarget(fan: 0, rpm: 4100)
        #expect(smc.value("F0md") == 1)
        #expect(smc.value("F0Tg") == 4100)
    }

    @Test
    func intelForcesFansThroughTheBitmaskInFpe2() throws {
        let smc = FakeSMC.intel()
        let engine = FanControlEngine.testing(smc)
        try engine.setTarget(fan: 1, rpm: 3000)
        #expect(smc.keys["FS! "]?.bytes == [0, 0b10])
        #expect(smc.keys["F1Tg"]?.bytes == [0x2E, 0xE0]) // 3000 × 4 = 0x2EE0
        try engine.setTarget(fan: 0, rpm: 2000)
        #expect(smc.keys["FS! "]?.bytes == [0, 0b11])
        #expect(engine.snapshot().fans.allSatisfy { $0.isManual })

        try engine.setAutomatic(fan: 1)
        #expect(smc.keys["FS! "]?.bytes == [0, 0b01])
        #expect(engine.resetAll().isEmpty)
        #expect(smc.keys["FS! "]?.bytes == [0, 0])
    }

    @Test
    func theOldestIntelRaisesTheFloorAndRestoresTheOriginal() throws {
        let smc = FakeSMC.intelFloorOnly()
        let store = MemoryFloorStore()
        let engine = FanControlEngine.testing(smc, floorStore: store)
        try engine.setTarget(fan: 0, rpm: 3000)
        #expect(smc.value("F0Mn") == 3000)
        #expect(store.floors == [0: 1500])
        // The range still starts at the original minimum.
        #expect(engine.snapshot().fans[0].minRPM == 1500)
        #expect(try engine.setTarget(fan: 0, rpm: 100) == 1500)

        // A helper that restarts after a crash still knows the original.
        try engine.setTarget(fan: 0, rpm: 4000)
        let restarted = FanControlEngine.testing(smc, floorStore: store)
        #expect(restarted.resetAll().isEmpty)
        #expect(smc.value("F0Mn") == 1500)
        #expect(store.floors.isEmpty)
    }

    @Test
    func resetAllOnlyWritesWhatIsntAutomaticAlready() {
        let smc = FakeSMC.appleSilicon()
        let engine = FanControlEngine.testing(smc)
        #expect(engine.resetAll().isEmpty)
        #expect(smc.writes.isEmpty)
        // A fan a crashed run left manual.
        smc.set("F1md", type: "ui8 ", size: 1, value: 1)
        #expect(engine.resetAll().isEmpty)
        #expect(smc.writes.map(\.key) == ["F1md"])
        #expect(smc.value("F1md") == 0)
    }

    /// A crash would restart the helper over and over.
    @Test
    func numbersThatMakeNoSenseDontCrashTheHelper() {
        #expect(FanControlError.noSuchFan(.max).description.hasPrefix("No fan"))
        #expect(FanControlError.targetNotApplied(fan: 0, wrote: 3000, readBack: 1e30).description.contains("3000 rpm"))
        #expect(FanControlError.targetNotApplied(fan: 0, wrote: 3000, readBack: nil).description == "Fan 1 didn't take 3000 rpm (reads nothing)")
        let smc = FakeSMC.appleSilicon()
        smc.set("FNum", type: "flt ", size: 4, value: 1e30)
        #expect(FanControlEngine.probe(smc).fanCount == 8)
    }

    @Test
    func controlIsRefusedWhereItIsntPossible() {
        let fanless = FakeSMC()
        let engine = FanControlEngine.testing(fanless)
        #expect(throws: FanControlError.notSupported(.fanless)) { try engine.setTarget(fan: 0, rpm: 3000) }
        let m5 = FanControlEngine.testing(FakeSMC.appleSilicon())
        #expect(throws: FanControlError.noSuchFan(5)) { try m5.setManual(fan: 5) }
    }
}
