import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct RadialTests {
    @MainActor
    final class FakePresenter: RadialPresenting {
        var log: [String] = []
        var center = CGPoint.zero
        func prepare() {}
        func show(center: CGPoint) { log.append("show"); self.center = center }
        func hide() { log.append("hide") }
        func close() { log.append("close") }
    }

    /// A ring with a made-up pointer, keyboard and clock.
    @MainActor
    final class Rig {
        var pointer = CGPoint(x: 700, y: 450)
        var modifiers: NSEvent.ModifierFlags = []
        var time = 0.0
        var tracking = 0
        var ran: [String] = []
        let presenter = FakePresenter()
        var rings: [RadialRing] = []
        private var tick: (@MainActor () -> Void)?

        var environment: RadialSession.Environment {
            RadialSession.Environment(
                pointer: { self.pointer }, modifiers: { self.modifiers },
                visibleFrame: { CGRect(x: 0, y: 0, width: 1440, height: 900) },
                track: { tick in
                    self.tracking += 1
                    self.tick = tick
                    return { self.tracking -= 1; self.tick = nil }
                },
                now: { self.time }
            )
        }

        lazy var session = RadialSession(
            environment: environment, presenter: { self.presenter },
            slices: { ring in
                ring.items.map { RadialSlice(id: $0.id, title: $0.target.value, icon: .symbol("star"), target: $0.target) }
            },
            ring: { id in self.rings.first { $0.id == id } }, run: { self.ran.append($0.title) }
        )

        func ring(_ names: [String]) -> RadialRing {
            RadialRing(name: "Main", items: names.map { RadialItem(target: LaunchTarget(kind: .file, value: $0)) })
        }

        /// Moves the pointer from the ring's middle.
        func point(_ dx: CGFloat, _ dy: CGFloat) {
            pointer = CGPoint(x: presenter.center.x + dx, y: presenter.center.y + dy)
            tick?()
        }

        func pass() { tick?() }
    }

    private let shortcut = ToolShortcut(keyCode: 49, modifiers: [.control, .option])

    @Test
    func directionsPickSlices() {
        #expect(RadialGeometry.slice(dx: 0, dy: 100, count: 4) == 0)
        #expect(RadialGeometry.slice(dx: 100, dy: 0, count: 4) == 1)
        #expect(RadialGeometry.slice(dx: 0, dy: -100, count: 4) == 2)
        #expect(RadialGeometry.slice(dx: -100, dy: 0, count: 4) == 3)
        #expect(RadialGeometry.slice(dx: -5, dy: 100, count: 4) == 0)
        #expect(RadialGeometry.slice(dx: 10, dy: 10, count: 4) == nil)
        #expect(RadialGeometry.slice(dx: 100, dy: 0, count: 0) == nil)
        for count in 1...12 {
            for index in 0..<count {
                let unit = RadialGeometry.unit(index, count: count)
                #expect(RadialGeometry.slice(dx: unit.x * 112, dy: unit.y * 112, count: count) == index)
            }
        }
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(screen.contains(CGRect(origin: RadialLayout.center(.zero, in: screen), size: .zero).insetBy(dx: -150, dy: -150)))
    }

    @Test
    func holdingPointingAndLettingGoRuns() {
        let rig = Rig()
        rig.modifiers = [.control, .option]
        rig.session.begin(rig.ring(["a", "b", "c", "d"]), trigger: .shortcut(shortcut), activation: .pressOrHold, atPointer: true)
        #expect(rig.session.isHeld && rig.tracking == 1)
        rig.point(3, 0)
        #expect(rig.session.highlighted == nil)
        rig.point(110, 0)
        #expect(rig.session.highlighted == 1)
        rig.modifiers = [.control]
        rig.pass()
        #expect(rig.ran == ["b"] && !rig.session.isOpen && rig.tracking == 0 && rig.presenter.log == ["show", "hide"])
    }

    @Test
    func aTapLeavesItOpenForAClick() {
        let rig = Rig()
        rig.session.begin(rig.ring(["a", "b"]), trigger: .shortcut(shortcut), activation: .pressOrHold, atPointer: true)
        rig.pass()
        #expect(rig.session.isOpen && !rig.session.isHeld)
        rig.point(0, -110)
        rig.session.click()
        #expect(rig.ran == ["b"])
        rig.session.begin(rig.ring(["a"]), trigger: .shortcut(shortcut), activation: .hold, atPointer: true)
        rig.pass()
        #expect(!rig.session.isOpen, "hold only: letting go puts it away")
        rig.session.begin(rig.ring(["a"]), trigger: .shortcut(shortcut), activation: .press, atPointer: false)
        #expect(!rig.session.isHeld && rig.presenter.center == CGPoint(x: 720, y: 450))
        rig.point(200, 0)
        rig.session.click()
        #expect(!rig.session.isOpen && rig.ran == ["b"])
    }

    @Test
    func aMouseButtonOwnsItsRing() {
        let rig = Rig()
        rig.session.begin(rig.ring(["a", "b"]), trigger: .button(3), activation: .pressOrHold, atPointer: true)
        rig.point(0, 100)
        rig.session.buttonReleased(4)
        #expect(rig.session.isOpen)
        rig.session.buttonReleased(3)
        #expect(rig.ran == ["a"])
    }

    @Test
    func anUntouchedRingClosesItself() {
        let rig = Rig()
        rig.session.begin(rig.ring(["a"]), trigger: .click, activation: .pressOrHold, atPointer: true)
        rig.time = RadialSession.idleLimit - 1
        rig.pass()
        #expect(rig.session.isOpen)
        rig.time = RadialSession.idleLimit + 1
        rig.pass()
        #expect(!rig.session.isOpen && rig.tracking == 0)
        #expect(!rig.session.begin(RadialRing(), trigger: .click, activation: .press, atPointer: true))
        #expect(rig.tracking == 0)
    }

    @Test
    func theKeyboardDrivesItToo() {
        let rig = Rig()
        rig.session.begin(rig.ring(["a", "b", "c"]), trigger: .click, activation: .pressOrHold, atPointer: true)
        #expect(rig.session.key(kVK_LeftArrow, characters: nil) && rig.session.highlighted == 2)
        #expect(rig.session.key(kVK_RightArrow, characters: nil) && rig.session.highlighted == 0)
        #expect(!rig.session.key(kVK_ANSI_X, characters: "x"))
        #expect(rig.session.key(kVK_ANSI_2, characters: "2") && rig.ran == ["b"])
        rig.session.begin(rig.ring(["a"]), trigger: .click, activation: .pressOrHold, atPointer: true)
        #expect(rig.session.key(kVK_Escape, characters: nil) && !rig.session.isOpen)
    }

    @Test
    func ringsOpenRingsAndStepBack() {
        let rig = Rig()
        var outer = rig.ring(["a"]), inner = rig.ring(["z"])
        outer.items.append(RadialItem(target: LaunchTarget(kind: .ring, value: inner.id.uuidString)))
        inner.items.append(RadialItem(target: LaunchTarget(kind: .ring, value: outer.id.uuidString)))
        rig.rings = [outer, inner]
        rig.session.begin(outer, trigger: .click, activation: .pressOrHold, atPointer: true)
        rig.session.select(1)
        #expect(rig.session.isSubring && rig.session.current?.ring.id == inner.id && rig.ran.isEmpty)
        rig.session.select(1)
        #expect(!rig.session.isSubring, "going round comes back instead of piling up")
        rig.session.select(1)
        rig.session.stepBack()
        #expect(rig.session.isOpen && rig.session.current?.ring.id == outer.id)
        rig.session.stepBack()
        #expect(!rig.session.isOpen)
    }

    @Test
    func savedRingsAreCleaned() throws {
        let one = RadialRing(name: "1", shortcut: shortcut, mouseButton: 3, items: (0..<20).map {
            RadialItem(target: LaunchTarget(kind: .file, value: "/\($0)"))
        })
        let two = RadialRing(name: "2", shortcut: shortcut, mouseButton: 3, items: [
            RadialItem(target: LaunchTarget(kind: .keys)), RadialItem(target: LaunchTarget(kind: .media, value: "eject")),
        ])
        let clean = RadialSupport.sanitized([one, two, one])
        #expect(clean.count == 2 && clean[0].items.count == RadialSupport.maxItems)
        #expect(clean[1].shortcut == nil && clean[1].mouseButton == nil && clean[1].items.isEmpty)
        #expect(RadialSupport.decode(Data("junk".utf8)).first?.items.isEmpty == false)
        #expect(RadialSupport.decode(try JSONEncoder().encode([one])).first?.id == one.id)
        // A slice from a newer version is dropped, not the ring.
        let json = #"[{"name":"x","items":[{"id":"\#(UUID())","name":"","target":{"kind":"hologram","value":"1"}},{"id":"\#(UUID())","name":"","target":{"kind":"file","value":"/a"}}]}]"#
        #expect(RadialSupport.decode(Data(json.utf8)).first?.items.count == 1)
    }

    // MARK: Module

    @Test
    func theModuleTapsTheMouseOnlyForARingThatWantsIt() async {
        await withLaunchDefaults { defaults in
            let shortcuts = FakeShortcuts(), rig = Rig(), recorder = LaunchRecorder()
            var watched: [Set<Int>] = []
            var handler: RadialMouseTrigger.Handler?
            var lose: (() -> Void)?
            let module = RadialMenuModule(launchContext(defaults, control: .allowed), environment: .init(
                shortcuts: shortcuts.center, system: recorder.system, session: rig.environment, makePresenter: { _ in rig.presenter },
                makeMouseTrigger: { onLost, given in
                    handler = given
                    lose = onLost
                    return { watched.append($0); return true }
                }
            ))
            module.start()
            #expect(shortcuts.held.count == 1 && watched.isEmpty)
            let starter = RadialSupport.starter()[0].shortcut!
            rig.modifiers = starter.flags
            shortcuts.press(starter)
            #expect(module.session?.isHeld == true)
            shortcuts.press(starter)
            #expect(module.session?.isOpen == false)

            var ring = module.options.rings[0]
            ring.mouseButton = 3
            module.options.update(ring)
            #expect(watched == [[3]] && module.isWatchingButtons)
            handler?(3, true)
            #expect(module.session?.isHeld == true)
            rig.point(0, 110)
            handler?(3, false)
            #expect(recorder.log == ["media playPause"])

            // macOS took the tap away: nobody will see the button let go.
            handler?(3, true)
            #expect(module.session?.isHeld == true)
            lose?()
            #expect(module.session?.isOpen == false && !module.isWatchingButtons)
            rig.modifiers = starter.flags
            shortcuts.press(starter)
            #expect(module.isWatchingButtons && watched == [[3], [3]])
            shortcuts.press(starter)

            ring.mouseButton = nil
            module.options.update(ring)
            #expect(watched.last == [] && !module.isWatchingButtons)
            ring.mouseButton = 4
            module.options.update(ring)
            module.stop()
            #expect(watched.last == [] && shortcuts.held.isEmpty && rig.tracking == 0 && rig.presenter.log.last == "close")
        }
    }

    @Test
    func aMouseButtonAsksOnlyForWhatIsMissing() async {
        await withLaunchDefaults { defaults in
            for (status, asks) in [(PermissionStatus.allowed, 0), (.limited, 0), (.denied, 1)] {
                let context = launchContext(defaults, control: status)
                var asked = 0
                context.permissions.requester = .init(
                    control: { _, _ in asked += 1 }, screenRecording: {}, inputMonitoring: {}, open: { _ in }
                )
                RadialMenuModule(context).askForPermission()
                #expect(asked == asks, "\(status)")
                #expect((context.permissions.guideShown == .accessibility) == (asks == 1))
            }
        }
    }

    @Test
    func aToolThatsOffLeavesNoSlice() async {
        await withLaunchDefaults { defaults in
            let module = RadialMenuModule(launchContext(defaults))
            let ring = RadialRing(items: [
                RadialItem(target: LaunchTarget(kind: .tile, value: "gone.tile")),
                RadialItem(name: "Mine", target: LaunchTarget(kind: .url, value: "www.example.com")),
            ])
            #expect(module.slices(for: ring).map(\.title) == ["Mine"])
        }
    }

    @Test
    func renders() async throws {
        try await withLaunchDefaults { defaults in
            let slices = [
                LaunchTarget(kind: .app, value: "/System/Applications/Notes.app"), LaunchTarget(kind: .media, value: "playPause"),
                LaunchTarget(kind: .file, value: "/Applications"), LaunchTarget(kind: .url, value: "example.com"),
                LaunchTarget(kind: .app, value: "/System/Applications/Calendar.app"), LaunchTarget(kind: .keys, keys: shortcut),
                LaunchTarget(kind: .media, value: "next"), LaunchTarget(kind: .app, value: "/System/Applications/Music.app"),
            ].map { target in
                let resolver = LaunchTargetResolver()
                return RadialSlice(id: UUID(), title: resolver.title(target) ?? "", icon: resolver.icon(target), target: target)
            }
            for (name, highlighted, tint) in [("ring", nil, RadialTint.paper), ("ring-pointing", 1, .blue), ("ring-app", 0, .paper)] as [(String, Int?, RadialTint)] {
                _ = try renderToolView(
                    RadialWheel(slices: slices, tint: tint, highlighted: highlighted, title: "Main", isStill: true)
                        .background(Color(white: 0.45)), name: name, width: RadialLayout.panelSize)
            }
            _ = try renderToolView(
                RadialWheel(slices: Array(slices.prefix(3)), tint: .green, title: "Main", isSubring: true, isStill: true)
                    .background(Color(white: 0.45)), name: "ring-back", width: RadialLayout.panelSize)
            let module = RadialMenuModule(launchContext(defaults))
            _ = try renderToolView(VStack(spacing: 0) {
                RadialSettingsView(module: module, options: module.options)
            }.settingsTheme(), name: "ring-settings", width: 560)
        }
    }
}
