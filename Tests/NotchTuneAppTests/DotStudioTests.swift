import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Listens where DotStudio would, and answers as it does.
final class FakeDotStudio: @unchecked Sendable {
    let path: String
    private let queue = DispatchQueue(label: "test.dotstudio")
    private var server: Int32 = -1
    private var client: Int32 = -1
    private var heard: [[String: Any]] = []
    private var state = FakeDotStudio.state()
    private var saysHello = true

    init() {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("ds-\(UUID().uuidString.prefix(8)).sock").path
    }

    deinit { quit() }

    static let ids = (0..<9).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }
    static let names = ["Tidewater", "Night Sky", "Penguin Parade", "Slow Rain", "Window Light", "Universe", "Dot Matrix", "Risograph", "Blueprint"]

    static func state() -> [String: Any] {
        [
            "event": "state", "setup": "ready", "somethingNew": ["a": 1],
            "styles": ids.indices.map {
                ["id": ids[$0].uuidString, "name": names[$0], "kind": $0 < 6 ? "scene" : "look", "stamp": "s\($0)"]
            },
            "screensaver": ["now": ids[1].uuidString, "lineup": [ids[1].uuidString, ids[3].uuidString]],
            "wallpaper": ["isOn": true, "style": ids[0].uuidString, "follows": false, "isPaused": false],
            "lyrics": [
                "style": "sky",
                "styles": [
                    ["id": "sky", "name": "Sky", "family": "Album cover", "isPinned": true],
                    ["id": "stack", "name": "Stack", "family": "Album cover"], ["id": "walk", "name": "Walk", "family": "Phone"],
                ],
                "onScreensaver": true, "onLockScreen": false, "canLockScreen": true, "onDesktop": false,
                "overWindows": false, "keepsAwake": true, "size": 1.0, "minSize": 0.6, "maxSize": 1.6, "step": 0.1,
            ],
            "update": ["canCheck": true, "isReady": false],
        ]
    }

    func open(saysHello: Bool = true) {
        queue.sync {
            self.saysHello = saysHello
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            unlink(path)
            self.server = socket(AF_UNIX, SOCK_STREAM, 0)
            let size = socklen_t(MemoryLayout<sockaddr_un>.size)
            _ = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(self.server, $0, size) }
            }
            listen(self.server, 4)
        }
        let listening = queue.sync { self.server }
        Thread.detachNewThread { [weak self] in
            // Only this thread closes it: closing it elsewhere waits for good
            // when this one has just gone back to `accept`.
            defer { close(listening) }
            while self?.isListening(on: listening) == true {
                var waits = pollfd(fd: listening, events: Int16(POLLIN), revents: 0)
                guard poll(&waits, 1, 50) > 0 else { continue }
                let client = accept(listening, nil, nil)
                guard client >= 0 else { return }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                self?.queue.sync { self?.client = client }
                Self.read(client) { self?.handle($0) }
            }
        }
    }

    private func isListening(on socket: Int32) -> Bool { queue.sync { server == socket } }

    private static func read(_ client: Int32, _ line: (Data) -> Void) {
        var pending = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(client, &buffer, buffer.count)
            guard count > 0 else { return }
            pending.append(contentsOf: buffer[0..<count])
            while let end = pending.firstIndex(of: 0x0A) {
                line(Data(pending[pending.startIndex..<end]))
                pending = Data(pending[(end + 1)...])
            }
        }
    }

    private func handle(_ line: Data) {
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        queue.sync { heard.append(request) }
        guard queue.sync(execute: { saysHello }) else { return }
        switch request["op"] as? String {
        case "hello":
            say(["event": "welcome", "protocol": 1, "version": "1.9.1"])
            say(["event": "aNewerThing", "x": 1])
            say(queue.sync { state })
        case "stills":
            for id in request["styles"] as? [String] ?? [] {
                let index = Self.ids.firstIndex { $0.uuidString == id } ?? 0
                say(["event": "still", "style": id, "stamp": "s\(index)", "jpeg": Self.picture(index).base64EncodedString()])
            }
        default:
            break
        }
    }

    func say(_ event: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: event) else { return }
        data.append(0x0A)
        let client = queue.sync { self.client }
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = write(client, buffer.baseAddress! + offset, buffer.count - offset)
                guard count > 0 else { return }
                offset += count
            }
        }
    }

    func change(_ edit: (inout [String: Any]) -> Void) {
        let new = queue.sync { () -> [String: Any] in
            edit(&state)
            return state
        }
        say(new)
    }

    var requests: [[String: Any]] { queue.sync { heard } }
    var ops: [String] { requests.compactMap { $0["op"] as? String } }

    func quit() {
        queue.sync {
            if client >= 0 { shutdown(client, SHUT_RDWR); close(client) }
            client = -1
            server = -1
            unlink(path)
        }
    }

    /// Something to look at for each style.
    static func picture(_ index: Int) -> Data {
        let size = CGSize(width: 448, height: 280)
        let context = CGContext(
            data: nil, width: 448, height: 280, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        func color(_ hue: Double, _ brightness: Double) -> CGColor {
            NSColor(calibratedHue: hue.truncatingRemainder(dividingBy: 1), saturation: 0.62, brightness: brightness, alpha: 1).cgColor
        }
        let hue = 0.55 + Double(index) * 0.13
        let sky = CGGradient(colorsSpace: nil, colors: [color(hue, 0.16), color(hue + 0.06, 0.55), color(hue + 0.42, 0.95)] as CFArray, locations: [0, 0.6, 1])!
        context.drawLinearGradient(sky, start: CGPoint(x: 0, y: 280), end: CGPoint(x: 120, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.setFillColor(color(hue + 0.45, 1))
        context.fillEllipse(in: CGRect(x: 290 - index * 14, y: 96, width: 74, height: 74))
        context.setFillColor(color(hue + 0.02, 0.12))
        for step in 0..<9 {
            let height = 40 + CGFloat((step * 37 + index * 23) % 50)
            context.fillEllipse(in: CGRect(x: CGFloat(step) * 56 - 40, y: -height * 0.5, width: 120, height: height))
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        _ = size
        return data as Data
    }
}

/// NotchTune's half of the connection, against a pretend DotStudio on a real
/// socket. The one on this Mac is never looked for or opened.
@MainActor
@Suite(.serialized)
struct DotStudioTests {
    @MainActor
    final class Mac {
        let app = FakeDotStudio()
        var installed: DotStudioLink.Installed? = .init(url: URL(fileURLWithPath: "/System/Applications/Clock.app"), remote: 1)
        var isRunning = true
        var opened: [Bool] = []
        private(set) var hasOpened: (@MainActor () -> Void)?
        var stepsAside = 0
        private var fire: (() -> Void)?

        func system(tries: [Double] = [0, 0.05, 0.1, 0.2], patience: Duration = .seconds(3), breather: Double = 0.05) -> DotStudioLink.System {
            var system = DotStudioLink.System()
            system.installed = { [weak self] in self?.installed }
            system.isRunning = { [weak self] in self?.isRunning ?? false }
            system.open = { [weak self] _, quietly, done in
                self?.opened.append(quietly)
                self?.hasOpened = done
            }
            system.trust = .milliseconds(200)
            system.stepAside = { [weak self] in self?.stepsAside += 1 }
            system.cameOrWent = { [weak self] fire in
                self?.fire = fire
                return SystemSignalToken { self?.fire = nil }
            }
            system.socket = app.path
            system.tries = tries
            system.patience = patience
            system.breather = breather
            return system
        }

        var isWatched: Bool { fire != nil }
        func cameOrWent() { fire?() }
    }

    private func wait(_ what: Comment, for seconds: Double = 5, until done: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(seconds)
        while !done(), .now < end { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(done(), what)
    }

    private func connected(_ mac: Mac) async -> DotStudioLink {
        mac.app.open()
        let link = DotStudioLink(system: mac.system())
        link.start(isOn: true)
        await wait("connects") { link.phase == .connected }
        return link
    }

    // MARK: What's said

    @Test
    func aRequestIsOneLineOfJSON() throws {
        func object(_ request: DotStudioRequest) throws -> [String: AnyHashable] {
            let line = DotStudioWire.line(request)
            #expect(line.last == 0x0A && line.filter { $0 == 0x0A }.count == 1)
            return try #require(JSONSerialization.jsonObject(with: line) as? [String: AnyHashable])
        }
        let id = FakeDotStudio.ids[2]
        #expect(try object(.hello(version: "2.7")) == [
            "op": "hello", "protocol": 1, "client": "NotchTune", "version": "2.7", "holdsMenu": true,
        ])
        #expect(try object(.playScreensaver(id)) == ["op": "playScreensaver", "style": id.uuidString])
        #expect(try object(.followScreensaver(false)) == ["op": "followScreensaver", "on": false])
        #expect(try object(.lyrics(.init(onDesktop: true, size: 1.2))) == ["op": "lyrics", "onDesktop": true, "size": 1.2])
        #expect(try object(.lyricsDisplay(key: "a", on: true)) == ["op": "lyricsDisplay", "display": "a", "on": true])
        #expect(try object(.answer(notice: "n", button: "b")) == ["op": "answer", "notice": "n", "button": "b"])
        #expect(try object(.open(.setup)) == ["op": "open", "page": "setup"])
        for (request, op) in [(DotStudioRequest.refresh, "refresh"), (.stopWallpaper, "stopWallpaper"), (.update, "update"), (.quit, "quit")] {
            #expect(try object(request) == ["op": AnyHashable(op)])
        }
    }

    @Test
    func aNewerOrOlderDotStudioStillReads() throws {
        func event(_ json: String) -> DotStudioWire.Event? { DotStudioWire.event(from: Data(json.utf8)) }
        #expect(event(#"{"event":"somethingElse"}"#) == nil && event("not json") == nil && event("{}") == nil)
        #expect(event(#"{"event":"failed","op":"update","message":"No."}"#) == .failed(message: "No."))
        let id = FakeDotStudio.ids[0]
        #expect(event(#"{"event":"still","style":"\#(id.uuidString)","stamp":"a"}"#) == .still(style: id, stamp: "a", jpeg: nil))
        // No lyrics, a setup and a kind this version has no name for.
        let small = #"{"event":"state","setup":"paused","styles":[{"id":"\#(id.uuidString)","name":"A","kind":"film","stamp":"1"}],"#
            + #""screensaver":{"lineup":[]},"wallpaper":{"isOn":false,"follows":false,"isPaused":false}}"#
        guard case let .state(state)? = event(small) else { return #expect(Bool(false), "a state without extras reads") }
        #expect(state.setup == .ready && state.styles.first?.kind == .scene && state.lyrics == nil && state.notices == nil)
        #expect(state.caption(for: .wallpaper) == "Off")
    }

    // MARK: The connection

    @Test
    func itSaysHelloAndShowsWhatDotStudioSays() async throws {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        #expect(mac.app.ops.first == "hello")
        #expect(link.state?.styles.count == 9 && link.state?.screensaver.now == FakeDotStudio.ids[1])
        mac.app.change { $0["wallpaper"] = ["isOn": false, "follows": false, "isPaused": false] }
        await wait("a change arrives") { link.state?.wallpaper.isOn == false }
        mac.app.say(["event": "failed", "op": "x", "message": "That didn't work."])
        await wait("what went wrong arrives") { link.failure == "That didn't work." }
        // A click it turned down isn't left looking done.
        let playing = link.state?.screensaver.now
        link.play(FakeDotStudio.ids[4], on: .screensaver)
        #expect(link.state?.screensaver.now == FakeDotStudio.ids[4])
        mac.app.say(["event": "failed", "op": "playScreensaver", "message": "That style isn't there any more."])
        await wait("it's put back") { link.state?.screensaver.now == playing && link.failure != nil }
        link.send(.refresh)
        #expect(link.failure == nil, "the next click starts afresh")
    }

    /// DotStudio says nothing when nothing changed.
    @Test
    func aClickThatChangedNothingIsntLeftLookingDone() async {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        let playing = link.state?.screensaver.now
        link.play(FakeDotStudio.ids[4], on: .screensaver)
        #expect(link.state?.screensaver.now == FakeDotStudio.ids[4])
        await wait("it's put back") { link.state?.screensaver.now == playing }
    }

    @Test
    func aClickShowsAtOnceAndIsPassedOn() async throws {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        let id = FakeDotStudio.ids[4]
        link.play(id, on: .screensaver)
        #expect(link.state?.screensaver.now == id)
        link.play(id, on: .wallpaper)
        #expect(link.state?.wallpaper.style == id && link.state?.wallpaper.isOn == true)
        await wait("both are sent") { mac.app.ops.contains("setWallpaper") }
        #expect(Array(mac.app.ops.suffix(2)) == ["playScreensaver", "setWallpaper"])
        #expect(mac.app.requests.last?["style"] as? String == id.uuidString)
    }

    @Test
    func theWallpaperComesFirstAndPausesWithOneClick() async {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        #expect(link.target == .wallpaper && DotStudioTarget.allCases.first == .wallpaper)
        link.pauseOrResumeWallpaper()
        #expect(link.state?.wallpaper.isPaused == true)
        await wait("paused") { mac.app.requests.last?["on"] as? Bool == true }
        link.pauseOrResumeWallpaper()
        #expect(link.state?.wallpaper.isPaused == false)
        await wait("and on again") { mac.app.requests.last?["on"] as? Bool == false }
        #expect(Array(mac.app.ops.suffix(2)) == ["pauseWallpaper", "pauseWallpaper"])
        mac.app.change { $0["wallpaper"] = ["isOn": false, "style": FakeDotStudio.ids[0].uuidString, "follows": false, "isPaused": false] }
        await wait("it's off") { link.state?.wallpaper.isOn == false }
        let asked = mac.app.ops.count
        link.pauseOrResumeWallpaper()
        #expect(link.state?.wallpaper.isPaused == false)
        link.send(.refresh)
        await wait("the next thing asked") { mac.app.ops.count > asked }
        #expect(mac.app.ops.count == asked + 1, "there's nothing to pause")
    }

    @Test
    func aKeyPausesItWhileTheTabIsOn() throws {
        var taken: [UInt32: ToolShortcut] = [:]
        let center = ToolShortcutCenter(registrar: .init(
            register: { shortcut, number in
                taken[number] = shortcut
                return EventHotKeyRef(bitPattern: Int(number))
            },
            unregister: { taken[UInt32(Int(bitPattern: $0))] = nil }
        ))
        let defaults = try #require(UserDefaults(suiteName: scratchSuite("dotstudio-key-\(UUID().uuidString)")))
        let key = DotStudioPauseKey(defaults: defaults, center: center)
        var presses = 0
        key.set(isOn: true) { presses += 1 }
        #expect(key.shortcut == nil && taken.isEmpty, "none until one is chosen")
        let shortcut = ToolShortcut(keyCode: 35, modifiers: [.control, .option])
        key.save(shortcut)
        key.set(isOn: true) { presses += 1 }
        #expect(DotStudioPauseKey(defaults: defaults, center: center).shortcut == shortcut && Array(taken.values) == [shortcut])
        center.fire(number: try #require(taken.keys.first))
        #expect(presses == 1)
        key.set(isOn: false) { presses += 1 }
        #expect(taken.isEmpty && key.shortcut == shortcut, "given up with the tab, and remembered")
        key.save(nil)
        key.set(isOn: true) { presses += 1 }
        #expect(taken.isEmpty && key.shortcut == nil)
    }

    @Test
    func theConnectionEndsWithTheTab() async {
        let mac = Mac()
        let link = await connected(mac)
        link.setOn(false)
        #expect(link.phase == .off && link.state == nil)
        link.play(FakeDotStudio.ids[0], on: .wallpaper)
        mac.cameOrWent()
        #expect(link.phase == .off, "it stays away until it's turned on")
        link.setOn(true)
        await wait("and comes back") { link.phase == .connected }
        #expect(!mac.app.ops.contains("setWallpaper"), "nothing is sent while it's off")
        link.stop()
        #expect(!mac.isWatched && link.phase == .off)
    }

    @Test
    func dotStudioQuittingAndComingBack() async {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        mac.isRunning = false
        mac.app.quit()
        mac.cameOrWent()
        #expect(link.phase == .closed && link.state == nil)
        // It says it has opened before it listens.
        mac.isRunning = true
        mac.cameOrWent()
        #expect(link.phase == .connecting)
        mac.app.open()
        await wait("it's tried again") { link.phase == .connected }
    }

    @Test
    func aDroppedConnectionIsMadeAgain() async {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        mac.app.quit()
        mac.app.open()
        await wait("a second hello") { mac.app.ops.filter { $0 == "hello" }.count == 2 && link.phase == .connected }
    }

    @Test
    func itGivesUpOnOneThatDoesntAnswer() async {
        let mac = Mac()
        // Nobody there.
        let link = DotStudioLink(system: mac.system(tries: [0, 0.02]))
        link.start(isOn: true)
        #expect(link.phase == .connecting)
        await wait("says so") { link.phase == .silent }
        link.stop()
        // Someone, but not DotStudio.
        mac.app.open(saysHello: false)
        let other = DotStudioLink(system: mac.system(tries: [0, 0.02], patience: .milliseconds(80)))
        other.start(isOn: true)
        await wait("says so too") { other.phase == .silent }
        #expect(mac.app.ops == ["hello", "hello"])
        other.stop()
    }

    @Test
    func oneThatNeverAnswersIsTriedTwiceAndLetGo() async {
        let mac = Mac()
        mac.app.open(saysHello: false)
        let link = DotStudioLink(system: mac.system(tries: [0, 0, 0, 0, 0, 0], patience: .milliseconds(60)))
        link.start(isOn: true)
        await wait("says so") { link.phase == .silent }
        #expect(mac.app.ops == ["hello", "hello"])
        link.stop()
    }

    @Test
    func oneThatKeepsHangingUpGetsABreather() async {
        let mac = Mac()
        mac.app.open()
        var system = mac.system(breather: 30)
        // However slow this Mac is, it hung up right away.
        system.rightAway = .seconds(600)
        let link = DotStudioLink(system: system)
        link.start(isOn: true)
        await wait("connects") { link.phase == .connected }
        mac.app.quit()
        mac.app.open()
        await wait("hears it go") { link.phase == .connecting }
        try? await Task.sleep(for: .milliseconds(300))
        #expect(link.phase == .connecting && mac.app.ops == ["hello"], "not called back at once")
        link.stop()
    }

    /// macOS says when it has opened; nothing else may.
    @Test
    func openingItConnects() async {
        let mac = Mac()
        mac.isRunning = false
        let link = DotStudioLink(system: mac.system())
        defer { link.stop() }
        link.start(isOn: true)
        link.openApp()
        mac.app.open()
        mac.isRunning = true
        mac.hasOpened?()
        await wait("connects") { link.phase == .connected }
    }

    /// It hangs up a moment before it's gone.
    @Test
    func quittingEndsTheTries() async {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        mac.app.quit()
        await wait("hears it go") { link.phase == .connecting }
        mac.isRunning = false
        await wait("and doesn't call it silent") { link.phase == .closed }
    }

    @Test
    func openingItIsQuietUnlessItHasToBeUpdated() {
        let mac = Mac()
        mac.isRunning = false
        let link = DotStudioLink(system: mac.system())
        link.start(isOn: true)
        #expect(link.phase == .closed)
        link.openApp()
        #expect(mac.opened == [true] && link.phase == .connecting)
        // It couldn't be opened.
        mac.hasOpened?()
        #expect(link.phase == .closed)
        link.stop()

        mac.installed?.remote = nil
        let old = DotStudioLink(system: mac.system())
        old.start(isOn: true)
        #expect(old.phase == .needsUpdate && !old.canConnect)
        old.openApp()
        #expect(mac.opened == [true, false])
        old.stop()
    }

    @Test
    func aStyleEditedWhileItsPictureIsDrawnIsAskedForAgain() async {
        let stills = DotStudioStills(), id = FakeDotStudio.ids[0]
        var asked = 0
        stills.request = { asked += $0.count }
        func keep(_ stamp: String) { stills.keep([.init(id: id, name: "A", kind: .scene, stamp: stamp)]) }
        keep("1")
        stills.show(id)
        await wait("asked") { asked == 1 }
        keep("2")
        stills.arrived(id, stamp: "1", jpeg: FakeDotStudio.picture(0))
        await wait("asked again") { asked == 2 }
        // Drawn from something newer than was heard of: once is enough.
        stills.arrived(id, stamp: "3", jpeg: FakeDotStudio.picture(0))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(asked == 2)
    }

    @Test
    func picturesAreAskedForOnceAndTogether() async {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        for id in FakeDotStudio.ids.prefix(4) { link.stills.show(id) }
        link.stills.show(FakeDotStudio.ids[0])
        await wait("they arrive, in any order") { FakeDotStudio.ids.prefix(4).allSatisfy { link.stills.still($0).glow != nil } }
        #expect(mac.app.ops.filter { $0 == "stills" }.count == 1)
        #expect((mac.app.requests.first { $0["op"] as? String == "stills" }?["styles"] as? [String])?.count == 4)
        let still = link.stills.still(FakeDotStudio.ids[0])
        #expect(still.tile?.width == 240 && still.large?.width == 448 && still.glow?.width == 64)
        // Put away with the tab, back without asking again.
        link.stills.putAway()
        #expect(still.tile == nil)
        link.stills.show(FakeDotStudio.ids[0])
        await wait("from what was kept") { still.tile != nil }
        #expect(mac.app.ops.filter { $0 == "stills" }.count == 1)
        // The style was edited.
        mac.app.change { state in
            var styles = state["styles"] as! [[String: Any]]
            styles[0]["stamp"] = "edited"
            state["styles"] = styles
        }
        await wait("a changed one is asked for") { mac.app.ops.filter { $0 == "stills" }.count == 2 }
    }

    @Test
    func itMakesRoomForAWindowItAsksFor() async {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        link.send(.refresh)
        link.play(FakeDotStudio.ids[0], on: .wallpaper)
        #expect(mac.stepsAside == 0)
        link.send(.open(.settings))
        #expect(mac.stepsAside == 1)
    }

    /// Against DotStudio itself, headless on a throwaway library: its Debug
    /// build run with DOTSTUDIO_REMOTE_SELFTEST=serve, and the socket it
    /// prints in NOTCHTUNE_DOTSTUDIO_SOCKET. Skipped without one.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOTCHTUNE_DOTSTUDIO_SOCKET"] != nil))
    func theRealOneUnderstandsAllOfIt() async throws {
        let mac = Mac()
        var system = mac.system(patience: .seconds(10))
        system.socket = try #require(ProcessInfo.processInfo.environment["NOTCHTUNE_DOTSTUDIO_SOCKET"])
        let link = DotStudioLink(system: system)
        link.start(isOn: true)
        defer { link.stop() }
        await wait("connects", for: 20) { link.phase == .connected }
        let first = try #require(link.state)
        #expect(first.setup == .ready && first.styles.count > 8 && first.lyrics != nil && first.update != nil)
        #expect(first.style(first.screensaver.now) != nil && first.style(first.wallpaper.style) != nil)
        #expect(Set(first.styles.map(\.kind)) == [.scene, .look])

        /// Sent without showing it at once, so what's seen is its answer.
        func ask(_ request: DotStudioRequest, _ what: Comment, until done: @escaping (DotStudioState) -> Bool) async {
            link.send(request)
            await wait(what, for: 20) { link.state.map(done) == true }
            #expect(link.failure == nil, what)
        }
        let other = try #require(first.styles.last { $0.id != first.screensaver.now }).id
        await ask(.playScreensaver(other), "plays another") { $0.screensaver.now == other }
        await ask(.setWallpaper(other), "wallpaper on") { $0.wallpaper.isOn && $0.wallpaper.style == other }
        await ask(.pauseWallpaper(true), "paused") { $0.wallpaper.isPaused }
        await ask(.pauseWallpaper(false), "resumed") { !$0.wallpaper.isPaused }
        await ask(.followScreensaver(true), "follows") { $0.wallpaper.follows }
        await ask(.followScreensaver(false), "on its own") { !$0.wallpaper.follows }
        await ask(.stopWallpaper, "off") { !$0.wallpaper.isOn }
        let lyrics = try #require(first.lyrics)
        let style = try #require(lyrics.styles.last { $0.id != lyrics.style }).id
        await ask(.lyrics(.init(style: style)), "lyrics style") { $0.lyrics?.style == style }
        await ask(.lyrics(.init(onScreensaver: !lyrics.onScreensaver)), "on the screensaver") {
            $0.lyrics?.onScreensaver == !lyrics.onScreensaver
        }
        await ask(.lyrics(.init(onDesktop: true)), "on the desktop") { $0.lyrics?.onDesktop == true }
        await ask(.lyrics(.init(overWindows: true)), "over windows") { $0.lyrics?.overWindows == true }
        await ask(.lyrics(.init(keepsAwake: false)), "lets it sleep") { $0.lyrics?.keepsAwake == false }
        await ask(.lyrics(.init(size: lyrics.maxSize)), "largest") { $0.lyrics?.size == lyrics.maxSize }
        await ask(.lyrics(.init(size: 1)), "usual size") { $0.lyrics?.size == 1 }
        await ask(.lyrics(.init(onDesktop: false)), "off the desktop") { $0.lyrics?.onDesktop == false }

        // One it doesn't have: said, and put back.
        link.play(UUID(), on: .screensaver)
        await wait("turned down") { link.failure != nil }
        #expect(link.state?.screensaver.now == other)
        link.play(try #require(first.styles.first).id, on: .screensaver)

        for style in first.styles { link.stills.show(style.id) }
        await wait("every picture", for: 60) { first.styles.allSatisfy { link.stills.still($0.id).large != nil } }
        let width = OverlayPanelController.preferredNotchOpenedPanelWidth
        for target in DotStudioTarget.allCases {
            link.target = target
            _ = try renderToolView(
                DotStudioPanelView(link: link, isLive: true), name: "dotstudio-real-\(target.rawValue)", width: width, settles: 0.5
            )
        }
    }

    // MARK: Words

    @Test
    func theLineUnderTheName() async throws {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        var state = try #require(link.state)
        #expect(state.caption(for: .screensaver) == "Takes turns with 1 more")
        state.screensaver.night = FakeDotStudio.ids[2]
        #expect(state.caption(for: .screensaver) == "Takes turns with 1 more, then Penguin Parade at night")
        state.screensaver.lineup = [FakeDotStudio.ids[1]]
        state.screensaver.night = nil
        #expect(state.caption(for: .screensaver) == "Plays when your Mac is idle")
        state.screensaver.displays = [.init(name: "Studio Display", style: FakeDotStudio.ids[0]), .init(name: "Built-in", style: nil)]
        #expect(state.caption(for: .screensaver) == "Studio Display: Tidewater\nBuilt-in: nothing")
        state.setup = .notChosen
        #expect(state.caption(for: .screensaver) == "DotStudio isn't this Mac's screensaver yet.")
        #expect(state.caption(for: .wallpaper) == "Playing on your desktop")
        state.wallpaper.isPaused = true
        #expect(state.caption(for: .wallpaper) == "Paused")
        state.wallpaper.status = "Paused on battery"
        #expect(state.caption(for: .wallpaper) == "Paused on battery")
        #expect(state.plays(FakeDotStudio.ids[1], on: .screensaver) && !state.plays(FakeDotStudio.ids[1], on: .wallpaper))
    }

    // MARK: The tab

    /// A model whose tabs and answers to the popup aren't anyone's. No
    /// waiting in here: other tests read the same defaults.
    private func withModel(_ mac: Mac, _ body: (AppModel) throws -> Void) rethrows {
        let keys = ["island.tabOrder", "island.hiddenTabs.v2", "island.addedTabs", DotStudioInvitation.answeredKey, DotStudioInvitation.timesKey, DotStudioPauseKey.key]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        keys.forEach(UserDefaults.standard.removeObject)
        defer {
            for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) }
        }
        let model = AppModel()
        model.dotStudio = DotStudioLink(system: mac.system())
        defer { model.dotStudio.stop() }
        try body(model)
    }

    @Test
    func withoutDotStudioItsTabIsNowhere() {
        let mac = Mac()
        mac.installed = nil
        withModel(mac) { model in
            model.startDotStudio()
            #expect(!model.islandListedTabs.contains(.dotStudio) && !model.isTabVisible(.dotStudio))
            #expect(!model.islandTabArrangement.bar.contains(.dotStudio))
            #expect(!SettingsSidebar.notchTabPages(order: model.islandListedTabs).contains(.dotStudio))
            // Even if it was on before DotStudio was removed.
            model.islandHiddenTabs.remove(.dotStudio)
            #expect(!model.islandVisibleTabs.contains(.dotStudio) && !model.islandTabArrangement.bar.contains(.dotStudio))
            // Installed since: it's there as it was.
            mac.installed = Mac().installed
            mac.cameOrWent()
            #expect(model.islandVisibleTabs.contains(.dotStudio))
        }
        let words = SettingsSearch.results(for: "dotstudio", available: [], absent: [.dotStudio], lang: LanguageManager.shared)
        #expect(words.isEmpty)
        #expect(SettingsSearch.results(for: "dotstudio", available: [], lang: LanguageManager.shared).entries.map(\.page) == [.dotStudio])
    }

    @Test
    func theTabIsOffUntilItsConnectedAndThatIsRemembered() {
        let mac = Mac()
        withModel(mac) { model in
            model.startDotStudio()
            #expect(!model.isTabVisible(.dotStudio) && model.islandListedTabs.last == .dotStudio)
            #expect(model.dotStudio.phase == .off)
            #expect(!SettingsSidebar.isArrangementCustomized(order: model.islandTabOrder, hidden: model.islandHiddenTabs))
            model.connectDotStudio()
            #expect(model.isTabVisible(.dotStudio) && model.islandActiveTab == .dotStudio)
            #expect(model.dotStudio.phase == .connecting, "its tab is the connection")
            #expect(!AppModel().islandHiddenTabs.contains(.dotStudio))
            #expect(UserDefaults.standard.stringArray(forKey: "island.hiddenTabs.v2") == [])

            NotchTabSettings.setShown(.dotStudio, false, in: model)
            #expect(model.dotStudio.phase == .off && model.islandActiveTab != .dotStudio)
            #expect(AppModel().islandHiddenTabs.contains(.dotStudio))
        }
    }

    // MARK: The popup

    @Test
    func itAsksOnceAndTakesNoForAnAnswer() throws {
        let mac = Mac()
        try withModel(mac) { model in
            let isFirstLaunch = !model.firstLaunchCompleted
            model.firstLaunchCompleted = true
            defer { if isFirstLaunch { model.firstLaunchCompleted = false } }
            model.startDotStudio()
            model.offerDotStudio()
            let notice = try #require(model.notice)
            #expect(notice.action == .connectDotStudio && notice.dismissTitle == "Not Now" && notice.appURL != nil)
            #expect(!notice.clearsOnceSeen, "it waits in the panel for an answer")
            model.waveOffNotice()
            #expect(model.notice == nil && model.dotStudioInvitation.isOver && !model.isTabVisible(.dotStudio))
            model.hasOfferedDotStudio = false
            model.offerDotStudio()
            #expect(model.notice == nil)
        }
    }

    @Test
    func yesPutsTheTabInTheNotch() {
        let mac = Mac()
        withModel(mac) { model in
            model.startDotStudio()
            model.post(DotStudioInvitation.notice(for: mac.installed))
            model.performNoticeAction()
            #expect(model.notice == nil && model.islandActiveTab == .dotStudio && model.dotStudioInvitation.isOver)
            #expect(model.dotStudio.phase == .connecting)
        }
    }

    @Test
    func itIsNotAskedForADotStudioThatCantOrForever() {
        let mac = Mac()
        mac.installed?.remote = nil
        withModel(mac) { model in
            model.startDotStudio()
            model.offerDotStudio()
            #expect(model.notice == nil, "one that can't be connected to isn't brought up")
            for _ in 0..<DotStudioInvitation.most { model.dotStudioInvitation.shown() }
            #expect(model.dotStudioInvitation.isOver)
        }
    }

    @Test
    func aViewTakingAnothersPlaceKeepsThePictures() async {
        let mac = Mac()
        let link = await connected(mac)
        defer { link.stop() }
        let id = FakeDotStudio.ids[0]
        link.stills.beginShowing()
        link.stills.show(id)
        await wait("arrives") { link.stills.still(id).tile != nil }
        link.stills.beginShowing()
        link.stills.endShowing()
        #expect(link.stills.still(id).tile != nil)
        link.stills.endShowing()
        #expect(link.stills.still(id).tile == nil)
    }

    // MARK: How it looks

    @Test
    func theTabInEveryState() async throws {
        let mac = Mac()
        let link = await connected(mac)
        for id in FakeDotStudio.ids { link.stills.show(id) }
        await wait("pictures") { FakeDotStudio.ids.allSatisfy { link.stills.still($0).tile != nil } }
        let width = OverlayPanelController.preferredNotchOpenedPanelWidth
        func render(_ name: String) throws -> CGSize {
            try renderToolView(DotStudioPanelView(link: link, isLive: true), name: name, width: width, settles: 0.4)
        }
        let wallpaper = try render("dotstudio-wallpaper")
        link.target = .screensaver
        let screensaver = try render("dotstudio-screensaver")
        #expect(abs(screensaver.height - wallpaper.height) < 1, "switching sides moves nothing")
        #expect(screensaver.height < 32 + 470, "fits a laptop's screen")
        link.target = .wallpaper
        link.pauseOrResumeWallpaper()
        _ = try render("dotstudio-wallpaper-resume")
        mac.app.change { state in
            var lyrics = state["lyrics"] as? [String: Any] ?? [:]
            lyrics.merge(["onDesktop": true, "overWindows": true, "size": 1.3]) { $1 }
            state["lyrics"] = lyrics
            state["wallpaper"] = ["isOn": true, "style": FakeDotStudio.ids[0].uuidString, "follows": true, "isPaused": true, "status": "Paused on battery"]
            state["setup"] = "notChosen"
            state["update"] = ["canCheck": true, "isReady": true]
            state["notices"] = [[
                "id": "newDisplay:a", "text": "Studio Display connected", "detail": "DotStudio isn't its screensaver yet",
                "buttons": [["id": "setUp", "title": "Set Up…"], ["id": "same", "title": "Use Same as Others"], ["id": "notNow", "title": "Not Now"]],
            ]]
        }
        await wait("the change") { link.state?.notices?.count == 1 }
        _ = try render("dotstudio-wallpaper-paused")
        link.target = .screensaver
        _ = try render("dotstudio-setup")
        mac.isRunning = false
        mac.app.quit()
        mac.cameOrWent()
        _ = try render("dotstudio-closed")
        link.stop()
        try renderToolView(VStack(spacing: 14) {
            NoticeBanner(notice: DotStudioInvitation.notice(for: mac.installed), onAction: {}, onDismiss: {}, isAlone: true)
            NoticeBanner(notice: DotStudioInvitation.notice(for: mac.installed), onAction: {}, onDismiss: {})
        }.padding(.horizontal, 14), name: "dotstudio-popup")
    }
}
