import AppKit
import NotchTuneCore
import SwiftUI
import Testing
@testable import NotchTuneApp

/// What hangs from the notch: its outline against the notch's, the dial, and
/// the finished row.
@MainActor
struct NotchDropTests {
    private static let working = NotchOutline(left: 306, right: 158, height: 32, radius: 16)
    private static let openPanel = NotchOutline(left: 260, right: 260, height: 180, radius: 22, isOpen: true)
    private static let wings = PopupLayout.wings(cutout: 200, top: 32)

    private func shape(
        join: NotchDropShape.Join = .closed, half: CGFloat = 154, height: CGFloat = 32, drop: CGFloat = 33
    ) -> NotchDropShape {
        NotchDropShape(join: join, left: half, right: half, height: join == .closed ? height : 0, radius: 10, drop: drop, ear: 6)
    }

    private let rect = CGRect(x: 0, y: 0, width: 800, height: 400)

    /// The notch's middle is at x 400 in `rect`.
    private func covers(_ shape: NotchDropShape, _ x: CGFloat, _ y: CGFloat) -> Bool {
        shape.path(in: rect).contains(CGPoint(x: 400 + x, y: y))
    }

    @Test
    func theClosedNotchItselfGrows() {
        let grown = shape()
        // Straight down from the top of the screen: no card under a pill.
        #expect(covers(grown, 152, 12) && covers(grown, -152, 40) && covers(grown, 0, 64))
        #expect(!covers(grown, 156, 40) && !covers(grown, 0, 66) && !covers(grown, 153, 64), "round at the bottom")
        let box = grown.path(in: rect).boundingRect
        #expect(abs(box.maxY - 65) < 0.01 && abs(box.width - 320) < 0.5)
        #expect(shape(drop: 0).path(in: rect).isEmpty)
    }

    @Test
    func underTheOpenNotchItStartsAtItsEdge() {
        let solid = shape(join: .open, half: 130, drop: 48)
        #expect(covers(solid, 0, 1) && covers(solid, 132, 0.5) && !covers(solid, 200, 1))
        #expect(abs(solid.path(in: rect).boundingRect.maxY - 48) < 0.01)
    }

    @Test
    func everyFrameOfItIsInOnePiece() {
        // Half grown, half squeezed, from a pill or from nothing.
        for join in [NotchDropShape.Join.closed, .open] {
            for height in [CGFloat(0), 24, 38] {
                for drop in stride(from: CGFloat(1), through: 60, by: 7) {
                    for half in stride(from: CGFloat(60), through: 200, by: 28) {
                        let shape = shape(join: join, half: half, height: height, drop: drop)
                        let path = shape.path(in: rect), box = path.boundingRect
                        #expect(box.width.isFinite && box.maxY <= shape.height + drop + 0.01 && box.minY >= -1)
                        #expect(path.contains(CGPoint(x: 400, y: shape.height + drop / 2)))
                    }
                }
            }
        }
    }

    @Test
    func theShapesNumbersComeBackAsTheyWere() {
        var drop = shape()
        let numbers = drop.animatableData
        drop.animatableData = .zero
        #expect(drop.drop == 0 && drop.left == 0)
        drop.animatableData = numbers
        #expect(drop.left == 154 && drop.height == 32 && drop.radius == 10 && drop.drop == 33 && drop.ear == 6)
        var half = numbers + numbers
        half.scale(by: 0.5)
        #expect(half == numbers && (numbers - numbers).magnitudeSquared == 0)
    }

    /// Around the cutout where there is one, in the pill's place on another
    /// display, and under the open notch.
    @Test
    func whereItGoes() {
        func place(_ outline: NotchOutline?, cutout: CGFloat = 200) -> NotchDropSurface.Place {
            .init(outline: outline, cutout: cutout, bareHeight: cutout > 0 ? 32 : 0)
        }
        #expect(place(nil).layout == Self.wings && place(nil).top == 32)
        #expect(place(Self.working).layout == Self.wings)
        #expect(place(nil, cutout: 0).layout == .row && place(nil, cutout: 0).top == 0)
        #expect(place(NotchOutline(left: 60, right: 60, height: 24, radius: 12), cutout: 0).top == 0, "in the pill's place")
        // Never a card of its own, glass or not.
        #expect(place(Self.openPanel).join == .open && place(Self.openPanel).layout == .row && place(Self.openPanel).top == 180)
    }

    /// One line is all beside the cutout, so that's where the pointer finds
    /// it; what's under the notch leaves the notch itself alone.
    @Test
    func thePointerCanReachEveryPopup() {
        let place = NotchDropSurface.Place(outline: nil, cutout: 200, bareHeight: 32)
        for look in ChargingStyle.Look.allCases {
            let size = SystemAlertRow.size(for: .sample(.charging), in: place.layout, charging: look), target = place.target(for: size)
            #expect(target.size.height >= 20 && target.size.width == size.width, "\(look)")
            #expect(target.top + target.size.height == place.top + size.height, "\(look)")
            #expect((target.top == 0) == (look == .oneLine), "\(look)")
        }
        let row = NotchDropSurface.Place(outline: nil, cutout: 0, bareHeight: 0)
        #expect(row.target(for: PopupSize(width: 200, height: 32)).size.height == 32)
    }

    /// What it may take is its class's, wherever it is.
    @Test
    func nothingOutgrowsItsClass() {
        let peek = FinishedPeek(sessionID: "a", title: "Codex finished", detail: String(repeating: "Edited files ", count: 20))
        for layout in [Self.wings, .wings(cutout: 162, top: 24), .wings(cutout: 230, top: 38), .row] {
            let level = NotchLevelRow.size(in: layout)
            #expect(level.height <= NotchClass.glance.reach)
            #expect(FinishedPeekRow.size(for: peek, in: layout).height <= NotchClass.notice.reach)
            for kind in SystemAlert.Kind.allCases {
                let size = SystemAlertRow.size(for: .sample(kind), in: layout)
                #expect(size.height <= kind.notchClass.reach && size.width <= 420, "\(kind)")
            }
            // The meter goes from one side to the other, as far from both.
            let meter = NotchLevelRow.meter(in: layout)
            if case .wings = layout {
                #expect(meter.lowerBound == PopupParts.inset && meter.upperBound == level.width - PopupParts.inset)
            } else {
                #expect(meter.lowerBound == PopupParts.rowSign && meter.upperBound <= level.width - PopupParts.rowSign)
            }
        }
    }

    @Test
    func theClassesAreInOrder() {
        #expect(NotchClass.glance < .notice && NotchClass.notice < .result && NotchClass.result < .request)
        #expect(NotchClass.allCases.filter(\.isCard) == [.result, .request])
        #expect(NotchClass(card: .completed) == .result && NotchClass(card: .waitingForApproval) == .request)
        #expect(NotchClass(card: .waitingForAnswer) == .request && NotchClass(card: nil) == .result)
        // A key's answer always comes out; a warning waits for a card to go.
        #expect(NotchClass.glance.comesOut(beside: .request) && !NotchClass.glance.canWait)
        #expect(!NotchClass.notice.comesOut(beside: .result) && NotchClass.notice.comesOut(beside: nil) && NotchClass.notice.canWait)
        #expect(NotchClass.request.stays == nil && NotchClass.request.screenShare > NotchClass.result.screenShare)
        #expect(SystemAlert.Kind.allCases.filter { $0.notchClass == .glance } == [.charging])
    }

    /// One at a time, and the one behind it is still there after.
    @Test
    func aLevelGoesFirst() {
        let gauge = NotchGauge(), alerts = NotchAlerts(), contents = NotchDropPresenter.Contents()
        alerts.canShow = { _ in true }
        func shown() -> NotchDropSurface.Kind? { NotchDropSurface.shown(gauge: gauge, alerts: alerts, contents: contents) }
        #expect(shown() == nil)
        alerts.show(.sample(.lowBattery))
        contents.preview(level: false, peek: FinishedPeek(sessionID: "a", title: "Codex finished", detail: "storefront"), alert: true)
        #expect(shown() == .alert)
        gauge.show(.init(kind: .volume, level: 0.4))
        contents.preview(level: true, peek: contents.peek, alert: true)
        #expect(shown() == .level)
        gauge.hide()
        #expect(shown() == .alert)
        contents.preview(level: false, peek: contents.peek)
        #expect(shown() == .peek)
    }

    @Test
    func theDialTurnsUnderItsNeedle() {
        func ticks(_ level: Double, _ side: DialTicks.Side) -> [(x: CGFloat, halfHeight: CGFloat)] {
            DialTicks(level: level, side: side).ticks(halfWidth: 151)
        }
        #expect(ticks(0, .below).isEmpty && ticks(1, .above).isEmpty, "nothing beyond either end")
        // But the rim goes on, so the wheel is as wide there.
        #expect(ticks(0, .past).allSatisfy { $0.x < 0 } && ticks(1, .past).allSatisfy { $0.x > 0 })
        for level in [0, 0.1, 0.5, 0.93, 1] {
            let all = DialTicks.Side.allCases.flatMap { ticks(level, $0).map(\.x) }
            #expect(all.min()! < -140 && all.max()! > 140 && abs(all.count - 57) <= 1, "\(level): \(all.count)")
        }
        #expect(ticks(0.5, .below).count == ticks(0.5, .above).count && ticks(0.5, .below).count > 12)
        #expect(ticks(0.5, .below).allSatisfy { $0.x < 0 && $0.x >= -154 } && ticks(0.5, .above).allSatisfy { $0.x > 0 })
        // Tallest at the needle, close together at the sides.
        let above = ticks(0.5, .above)
        #expect(above[0].halfHeight > above[3].halfHeight)
        #expect(above[1].x - above[0].x > above[above.count - 1].x - above[above.count - 2].x)
    }

    @Test
    func theFinishedRowIsAsWideAsItsWords() {
        func size(_ detail: String, _ layout: PopupLayout) -> PopupSize {
            FinishedPeekRow.size(for: FinishedPeek(sessionID: "a", title: "Codex finished", detail: detail), in: layout)
        }
        let long = String(repeating: "Edited files ", count: 20)
        #expect(size("storefront", .row).width == 226 && size(long, .row).width == 326)
        #expect(size("storefront", Self.wings) == size(long, Self.wings), "as wide as the notch and its wings")
    }

    @Test
    func aFinishedPeekStaysUnderThePointer() async {
        let model = AppModel()
        var changes = 0
        model.beginFinishedPeek(for: "a")
        model.onFinishedPeekChange = { changes += 1 }
        #expect(model.finishedPeek == nil, "no such session")
        model.holdFinishedPeek(true)
        #expect(model.finishedPeekSessionID == "a")
        model.openFinishedPeek()
        #expect(model.finishedPeekSessionID == nil && changes == 1)
        model.holdFinishedPeek(false)
        #expect(model.finishedPeekSessionID == nil)
    }

    // MARK: Pictures

    private struct Scene {
        var name: String
        var outline: NotchOutline?
        var cutout: CGFloat = 200
        var reading: NotchGauge.Reading?
        var peek: FinishedPeek?
        var alert: SystemAlert?
        var look = NotchLevelLook.dial
    }

    private func picture(_ scene: Scene) -> some View {
        let gauge = NotchGauge(), contents = NotchDropPresenter.Contents()
        gauge.linger = .seconds(60)
        if let reading = scene.reading { gauge.show(reading) }
        let alerts = NotchAlerts()
        alerts.canShow = { _ in true }
        if var alert = scene.alert { alert.seconds = 60; alerts.show(alert) }
        contents.preview(level: scene.reading != nil, peek: scene.peek, alert: scene.alert != nil)
        let surface = NotchDropSurface(
            gauge: gauge, alerts: alerts, contents: contents, outline: { scene.outline }, look: { scene.look }, cutout: scene.cutout, bareHeight: scene.cutout > 0 ? 32 : 0,
            earRadius: 6, out: NotchDropSurface.shown(gauge: gauge, alerts: alerts, contents: contents)
        )
        return ZStack(alignment: .top) {
            LinearGradient(colors: [.teal, .indigo], startPoint: .top, endPoint: .bottom)
            surface
            if scene.cutout > 0, scene.outline?.isOpen != true {
                // Where nothing can be drawn.
                UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
                    .fill(Color(white: 0.13)).frame(width: scene.cutout, height: 31)
            }
            if let outline = scene.outline, outline.isOpen {
                // The notch itself, which is drawn over it.
                UnevenRoundedRectangle(bottomLeadingRadius: outline.radius, bottomTrailingRadius: outline.radius)
                    .fill(.black)
                    .frame(width: outline.left + outline.right, height: outline.height)
                    .offset(x: (outline.right - outline.left) / 2)
            }
        }
        .frame(width: 700, height: scene.outline?.isOpen == true ? 260 : 110)
        .clipped()
    }

    @Test
    func renders() throws {
        func brightness(_ level: Double, _ name: String? = nil) -> NotchGauge.Reading { .init(kind: .brightness, level: level, name: name) }
        func volume(_ level: Double, muted: Bool = false) -> NotchGauge.Reading { .init(kind: .volume, level: level, isMuted: muted) }
        let peek = FinishedPeek(sessionID: "a", title: "Codex finished", detail: "Edited 4 files · Tests passed · 3m 12s")
        let solidPanel = NotchOutline(left: 260, right: 260, height: 180, radius: 22, isOpen: true)
        let scenes = [
            Scene(name: "bare", reading: brightness(0.81)),
            Scene(name: "working", outline: Self.working, reading: volume(0.62)),
            Scene(name: "bar", outline: Self.working, reading: brightness(0.7), look: .bar),
            Scene(name: "bar-low", reading: volume(0.0625), look: .bar),
            Scene(name: "muted", reading: volume(0.5, muted: true)),
            Scene(name: "monitor", cutout: 0, reading: brightness(0.3, "DELL U2723QE")),
            Scene(name: "finished", outline: NotchOutline(left: 134, right: 134, height: 32, radius: 16), peek: peek),
            Scene(name: "full", outline: Self.working, reading: volume(1), peek: peek),
            Scene(name: "open", outline: solidPanel, reading: brightness(0.5)),
            Scene(name: "open-bar", outline: Self.openPanel, reading: brightness(0.5), look: .bar),
            Scene(name: "charging", alert: .sample(.charging)),
            Scene(name: "charging-bar", outline: Self.working, alert: .sample(.charging), look: .bar),
            Scene(name: "hot", outline: Self.working, alert: .heat(nil, isThrottled: true)),
            Scene(name: "monitor-low", cutout: 0, alert: .sample(.lowBattery)),
            Scene(name: "low", alert: .sample(.lowBattery)),
            Scene(name: "disk", alert: .sample(.disk)),
            Scene(name: "monitor-finished", cutout: 0, peek: peek),
            Scene(name: "monitor-charging", cutout: 0, alert: .sample(.charging)),
            Scene(name: "open-disk", outline: solidPanel, alert: .sample(.disk)),
            Scene(name: "open-charging", outline: Self.openPanel, alert: .sample(.charging)),
        ]
        let sheet = VStack(spacing: 8) {
            ForEach(Array(stride(from: 0, to: scenes.count, by: 2)), id: \.self) { index in
                HStack(spacing: 8) {
                    picture(scenes[index])
                    picture(scenes[index + 1])
                }
            }
        }
        try renderToolView(sheet, name: "notch-drop", width: 1408, settles: 1.6)
    }

    /// Against the very top of the screen, where its glow has no room.
    @Test
    func aMonitorsAlertKeepsItsMeter() throws {
        for alert in [SystemAlert.sample(.charging), .sample(.disk), .sample(.charged)] {
            for look in NotchLevelLook.allCases {
                let host = NSHostingView(rootView: picture(Scene(name: "monitor", cutout: 0, alert: alert, look: look)))
                let window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 700, height: 110), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.setFrameSize(CGSize(width: 700, height: 110))
                RunLoop.main.run(until: .now.addingTimeInterval(1.2))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                window.orderOut(nil)
                let size = SystemAlertRow.size(for: alert, in: .row), scale = CGFloat(bitmap.pixelsHigh) / 110
                let left = 350 - size.width / 2 + PopupParts.rowSign
                // Along its middle, from its start to a little before its end.
                let lit = stride(from: left + 4, to: left + 150, by: 0.5).filter { x in
                    (bitmap.colorAt(x: Int(x * scale), y: Int(16 * scale))?.brightnessComponent ?? 0) > 0.15
                }
                #expect(lit.count > 80, "\(alert.kind) \(look): \(lit.count)")
            }
        }
    }

    /// Drawn as it moves: out of a lopsided notch, then with a finish on top.
    @Test
    func itGrowsOutOfTheNotch() async throws {
        let gauge = NotchGauge(), contents = NotchDropPresenter.Contents()
        gauge.linger = .seconds(60)
        var grown: [Bool] = []
        let host = NSHostingView(rootView: ZStack(alignment: .top) {
            Color.teal
            NotchDropSurface(
                gauge: gauge, alerts: NotchAlerts(), contents: contents, outline: { Self.working }, cutout: 200, bareHeight: 32, earRadius: 6,
                onGrown: { grown.append($0) }
            )
        }.frame(width: 700, height: 160))
        let size = CGSize(width: 700, height: 160)
        let window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 700, height: 160), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(size)

        /// How far down the black reaches in the middle.
        var frames: [NSImage] = []
        func reach() throws -> Int {
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = NSImage(size: size)
            image.addRepresentation(bitmap)
            frames.append(image)
            // Beside the dial, where nothing else is drawn.
            let scale = bitmap.pixelsHigh / 160, x = (350 - 105) * scale
            return (0..<160).last { y in (bitmap.colorAt(x: x, y: y * scale)?.brightnessComponent ?? 1) < 0.1 } ?? 0
        }
        /// Its reach as it moves. Not a sleep, in which another test could
        /// have the main thread until it's all over.
        func moves(through between: ClosedRange<Int>, _ comment: Comment? = nil) throws {
            var found: [Int] = [], slowest = Duration.zero
            for _ in 0..<24 {
                let start = ContinuousClock.now
                RunLoop.main.run(until: .now.addingTimeInterval(0.012))
                found.append(try reach())
                slowest = max(slowest, start.duration(to: .now))
            }
            // A Mac this busy didn't get to draw what's in between.
            guard slowest < .milliseconds(45) else { return }
            #expect(found.contains { between.contains($0) }, comment ?? "\(found)")
        }
        func reaches() throws -> [Int] {
            try (0..<16).map { _ in
                RunLoop.main.run(until: .now.addingTimeInterval(0.012))
                return try reach()
            }
        }
        func settles(at wanted: ClosedRange<Int>) async throws -> Bool {
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(50))
                if wanted.contains(try reach()) { return true }
            }
            return false
        }

        let level = 32 + Int(NotchLevelRow.size(in: .wings(cutout: 200, top: 32)).height), out = (level - 2)...level
        #expect(try reach() <= 32)
        gauge.show(.init(kind: .volume, level: 0.4))
        contents.preview(level: true, peek: nil)
        try moves(through: 36...51, "it grows, and isn't just there")
        #expect(try await settles(at: out))
        #expect(grown == [true], "what the notch showed makes way")
        // It stays as it is through a press.
        for level in [0.65, 1, 1] {
            gauge.show(.init(kind: .volume, level: level))
            #expect(try reaches().allSatisfy { out.contains($0) }, "\(level)")
        }
        // What finished meanwhile comes after it, in its place.
        contents.preview(level: false, peek: FinishedPeek(sessionID: "a", title: "Codex finished", detail: "Edited 4 files"))
        #expect(try await settles(at: 72...74))
        contents.preview(level: false, peek: nil)
        try moves(through: 36...68)
        #expect(try await settles(at: 0...32))
        #expect(grown == [true, false])
        window.orderOut(nil)
        try renderToolView(LazyVGrid(columns: [GridItem(), GridItem(), GridItem()], spacing: 4) {
            ForEach(Array(frames.enumerated()).filter { $0.offset % 3 == 1 }.prefix(48), id: \.offset) { _, frame in
                Image(nsImage: frame).resizable().aspectRatio(contentMode: .fit)
            }
        }, name: "drop-frames", width: 1200)
    }

    @Test
    func popupsRender() throws {
        var session = AgentSession(
            id: "done", title: "Codex · storefront", tool: .codex, origin: .live, attachmentState: .attached, phase: .completed,
            summary: "Done.", updatedAt: .now.addingTimeInterval(-20),
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty", workspaceName: "storefront", paneTitle: "codex", workingDirectory: "/tmp/storefront",
                terminalSessionID: "g"
            ),
            codexMetadata: CodexSessionMetadata(
                initialUserPrompt: "Fix the login redirect",
                lastUserPrompt: "Fix the login redirect",
                lastAssistantMessage: "The redirect now waits for the session to load, and both login tests pass. I also removed the old workaround in the router, since nothing calls it any more, and left a note in the changelog about the new behaviour."
            )
        )
        func toast(_ session: AgentSession) -> some View {
            CompletionToastView(
                session: session, referenceDate: .now, queuePosition: CompletionToastQueuePosition(index: 0, count: 3),
                totalSessionCount: 4, onJump: {}, onReply: { _ in }, onShowAll: {}
            )
        }
        let width = NotificationSurfaceMetrics.panelWidth
        let plain = session
        session.taskSummary = TaskSummary(fileCount: 4, fileNames: ["a.swift", "b.swift"], tests: .passed, duration: 192)
        for one in [plain, session] {
            let host = NSHostingView(rootView: toast(one).frame(width: width))
            #expect(abs(host.fittingSize.height - CompletionToastView.estimatedHeight(for: one, contentWidth: width)) <= 4)
        }
        let notice = AppNotice(
            message: "Allow NotchTune to control Ghostty, or jumping can't find your tab.", actionTitle: "Open Settings",
            action: .openPrivacyPane(.automation)
        )
        try renderToolView(VStack(spacing: 18) {
            toast(session)
            toast(plain)
            NoticeBanner(notice: notice, onAction: {}, onDismiss: {}, isAlone: true).padding(.horizontal, 14)
            NoticeBanner(notice: notice, onAction: {}, onDismiss: {}).padding(.horizontal, 14)
        }, name: "popups", width: width, settles: 0.9)
    }

    @Test
    func theSettingsPreviewShowsAFinish() throws {
        try renderToolView(VStack(spacing: 12) {
            ForEach([IslandAppearanceDisplayProfile.notch, .topBar], id: \.self) { profile in
                PersonalizationPreviewStage(
                    preferences: IslandAppearancePreferences(), profile: profile,
                    phase: .finished, phaseStartedAt: .now, isAutoCycling: true, lang: .shared
                )
                .frame(height: PersonalizationPreviewStage.height)
            }
        }, name: "preview-finished", width: 640, settles: 0.9)
    }

    /// A key press on the dial, as it's drawn from one moment to the next.
    @Test
    func theNeedleIsPushedByEveryTick() async throws {
        final class Stage: ObservableObject { @Published var level = 0.5 }
        struct Dial: View {
            @ObservedObject var stage: Stage
            var body: some View {
                LevelDial(level: stage.level, tint: V6Palette.paper).frame(width: 250, height: 24).padding(6).background(.black)
                    .animation(NotchMotion.wheel, value: stage.level)
            }
        }
        let stage = Stage(), host = NSHostingView(rootView: Dial(stage: stage))
        let window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 262, height: 36), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        var frames: [NSImage] = []
        /// The lowest part of the needle, from the middle: ticks don't reach there.
        func lean() throws -> CGFloat {
            RunLoop.main.run(until: .now.addingTimeInterval(0.012))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = NSImage(size: host.bounds.size)
            image.addRepresentation(bitmap)
            frames.append(image)
            let scale = CGFloat(bitmap.pixelsWide) / 262, y = Int(25.2 * scale)
            let lit = (0..<bitmap.pixelsWide).filter { (bitmap.colorAt(x: $0, y: y)?.brightnessComponent ?? 0) > 0.6 }
            return lit.isEmpty ? 0 : CGFloat(lit.reduce(0, +)) / CGFloat(lit.count) / scale - 131
        }
        for _ in 0..<6 { _ = try lean() }
        #expect(abs(try lean()) < 0.6, "straight down")
        frames = []
        stage.level = 0.5 + 3.0 / 48
        let leans = try (0..<30).map { _ in try lean() }
        #expect(leans.contains { $0 < -0.8 }, "\(leans)")
        for _ in 0..<30 { _ = try lean() }
        #expect(abs(try lean()) < 0.6, "and back")
        try renderToolView(LazyVGrid(columns: Array(repeating: GridItem(.fixed(262)), count: 4), spacing: 6) {
            ForEach(Array(frames.prefix(32).enumerated()), id: \.offset) { Image(nsImage: $0.element) }
        }, name: "dial-frames", width: 1080)
    }

    @Test
    func theDialsUpClose() throws {
        func row(_ kind: NotchGauge.Reading.Kind, _ level: Double, _ look: NotchLevelLook, muted: Bool = false) -> some View {
            NotchLevelRow(reading: .init(kind: kind, level: level, isMuted: muted), layout: .wings(cutout: 220, top: 38))
            .environment(\.levelLook, look)
            .scaleEffect(1.7)
            .frame(width: 560, height: 124)
        }
        // Not the usual way: that one leaves blurs out, and the glow is one.
        try renderBlurred(HStack(spacing: 40) {
            ForEach(NotchLevelLook.allCases, id: \.self) { look in
                VStack(spacing: 4) {
                    row(.brightness, 0.75, look)
                    row(.brightness, 0.12, look)
                    row(.volume, 0.5, look)
                    row(.volume, 0.02, look)
                    row(.volume, 1, look)
                    row(.volume, 0.4, look, muted: true)
                }
            }
        }.padding(30).frame(width: 1240).background(.black), name: "dials")
    }

    /// Every bar and ring that only tells how much.
    @Test
    func theBarsAndRings() throws {
        let tints = [IslandDesignPalette.Status.completed, IslandDesignPalette.Status.running, IslandDesignPalette.Status.waitingAggregate]
        let sheet = VStack(alignment: .leading, spacing: 14) {
            ForEach([0, 0.04, 0.37, 0.72, 1, .nan], id: \.self) { level in
                HStack(spacing: 16) {
                    LevelMeter(level: level, tint: tints[0])
                    LevelMeter(level: level, tint: tints[1], height: 4)
                }
            }
            LevelMeter(level: 0.6, height: 8)
            LevelMeter(level: 0.6, height: 8, isHeld: true)
            LevelMeter(level: 0.75, height: 8, limit: 0.5)
            LevelMeter(level: 0.3, height: 8, limit: 0.5)
            StackedLevelMeter(parts: [(0.34, tints[0]), (0.16, tints[1]), (0.1, tints[2])])
            HStack(spacing: 16) {
                ForEach([0, 0.18, 0.64, 1], id: \.self) { LevelRing(level: $0, size: 46, depth: 4.5) }
                LevelRing(level: 0.4, tint: tints[2], size: 11, depth: 2)
            }
        }
        .frame(width: 320)
        try renderBlurred(sheet.padding(30).background(.black), name: "bars")
    }

    @Test
    func theLookIsKept() throws {
        let defaults = try #require(UserDefaults(suiteName: "level-look-\(UUID().uuidString)"))
        #expect(NotchLevelLook.saved(in: defaults) == .dial)
        NotchLevelLook.bar.save(in: defaults)
        #expect(NotchLevelLook.saved(in: defaults) == .bar)
    }

    private func renderBlurred(_ view: some View, name: String) throws {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        guard let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_TOOLS_RENDER_DIR"] else { return }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
