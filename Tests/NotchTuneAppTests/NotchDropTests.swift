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
    private static let glassPanel = NotchOutline(left: 260, right: 260, height: 180, radius: 22, isOpen: true, isGlass: true)

    private func shape(_ outline: NotchOutline, join: NotchDropShape.Join = .closed, half: CGFloat = 130, drop: CGFloat = 48) -> NotchDropShape {
        NotchDropShape(join: join, outline: outline, left: half, right: half, drop: drop, ear: 6)
    }

    private let rect = CGRect(x: 0, y: 0, width: 800, height: 400)

    /// The notch's middle is at x 400 in `rect`.
    private func covers(_ shape: NotchDropShape, _ x: CGFloat, _ y: CGFloat) -> Bool {
        shape.path(in: rect).contains(CGPoint(x: 400 + x, y: y))
    }

    @Test
    func itHangsFromTheMiddleOfALopsidedNotch() {
        let drop = shape(Self.working)
        #expect(covers(drop, 0, 78) && covers(drop, -128, 55) && covers(drop, 128, 55))
        #expect(!covers(drop, -133, 60) && !covers(drop, 133, 60), "no wider than itself below the notch")
        #expect(covers(drop, -300, 10) && !covers(drop, 162, 10), "the notch keeps its own sides")
        // Soft inner corners where they meet.
        #expect(covers(drop, -132, 33) && covers(drop, 132, 33))
        let box = drop.path(in: rect).boundingRect
        #expect(abs(box.maxY - 80) < 0.01 && abs(box.minX - (400 - 306 - 6)) < 0.5 && abs(box.maxX - (400 + 158 + 6)) < 0.5)
    }

    @Test
    func itIsTheNotchsOwnSideWhereTheNotchIsNoWider() {
        let bare = shape(NotchOutline(left: 98, right: 98, height: 32, radius: 10))
        #expect(covers(bare, 128, 16) && covers(bare, -128, 16), "straight down from the top of the screen")
        #expect(shape(Self.working, drop: 0).path(in: rect).isEmpty)
    }

    @Test
    func underTheOpenNotchItStartsAtItsEdge() {
        let solid = shape(Self.glassPanel, join: .open)
        #expect(covers(solid, 0, 1) && covers(solid, 132, 0.5) && !covers(solid, 200, 1))
        #expect(abs(solid.path(in: rect).boundingRect.maxY - 48) < 0.01)
        // Nothing black joins glass: it floats a little below.
        let floating = shape(Self.glassPanel, join: .floating, drop: 56)
        #expect(!covers(floating, 0, 4) && covers(floating, 0, 12))
        #expect(abs(floating.path(in: rect).boundingRect.height - 48) < 0.01)
    }

    @Test
    func everyFrameOfItIsInOnePiece() {
        // Half grown, half squeezed, or beside a notch just as wide.
        for outline in [Self.working, NotchOutline(left: 131, right: 140, height: 24, radius: 12), NotchOutline(left: 0, right: 0, height: 0, radius: 0)] {
            for drop in stride(from: CGFloat(1), through: 120, by: 7) {
                for half in stride(from: CGFloat(60), through: 180, by: 24) {
                    let path = shape(outline, half: half, drop: drop).path(in: rect), box = path.boundingRect
                    #expect(box.width.isFinite && box.maxY <= outline.height + drop + 0.01 && box.minY >= -1)
                    #expect(path.contains(CGPoint(x: 400, y: outline.height + drop / 2)))
                }
            }
        }
    }

    @Test
    func theShapesNumbersComeBackAsTheyWere() {
        var drop = shape(Self.working)
        let numbers = drop.animatableData
        drop.animatableData = .zero
        #expect(drop.drop == 0 && drop.outline.left == 0)
        drop.animatableData = numbers
        #expect(drop.outline == Self.working && drop.left == 130 && drop.drop == 48 && drop.ear == 6)
        var half = numbers + numbers
        half.scale(by: 0.5)
        #expect(half == numbers && (numbers - numbers).magnitudeSquared == 0)
    }

    @Test
    func theDialTurnsUnderItsNeedle() {
        func ticks(_ level: Double, _ side: DialTicks.Side) -> [(x: CGFloat, halfHeight: CGFloat)] {
            DialTicks(level: level, side: side).ticks(halfWidth: 80)
        }
        #expect(ticks(0, .below).isEmpty && ticks(1, .above).isEmpty, "nothing beyond either end")
        #expect(ticks(0.5, .below).count == ticks(0.5, .above).count && ticks(0.5, .below).count > 12)
        #expect(ticks(0.5, .below).allSatisfy { $0.x < 0 && $0.x >= -83 } && ticks(0.5, .above).allSatisfy { $0.x > 0 })
        // Tallest at the needle, close together at the sides.
        let above = ticks(0.5, .above)
        #expect(above[0].halfHeight > above[3].halfHeight)
        #expect(above[1].x - above[0].x > above[above.count - 1].x - above[above.count - 2].x)
    }

    @Test
    func theFinishedRowIsAsWideAsItsWords() {
        let short = FinishedPeek(sessionID: "a", title: "Codex finished", detail: "storefront")
        let long = FinishedPeek(sessionID: "a", title: "Codex finished", detail: String(repeating: "Edited files ", count: 20))
        #expect(FinishedPeekRow.width(for: short) == NotchLevelRow.width)
        #expect(FinishedPeekRow.width(for: long) == 360)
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
            earRadius: 6, isLevelOut: scene.reading != nil, isPeekOut: scene.peek != nil,
            isAlertOut: scene.alert != nil
        )
        return ZStack(alignment: .top) {
            LinearGradient(colors: [.teal, .indigo], startPoint: .top, endPoint: .bottom)
            surface
            if let outline = scene.outline {
                // The notch itself, which is drawn over it.
                UnevenRoundedRectangle(bottomLeadingRadius: outline.radius, bottomTrailingRadius: outline.radius)
                    .fill(outline.isGlass ? Color.white.opacity(0.2) : .black)
                    .frame(width: outline.left + outline.right, height: outline.height)
                    .offset(x: (outline.right - outline.left) / 2)
            }
        }
        .frame(width: 700, height: scene.outline?.isOpen == true ? 300 : 210)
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
            Scene(name: "finished-level", outline: Self.working, reading: volume(1), peek: peek),
            Scene(name: "open", outline: solidPanel, reading: brightness(0.5)),
            Scene(name: "open-glass", outline: Self.glassPanel, reading: brightness(0.5), look: .bar),
            Scene(name: "charging", alert: .sample(.charging)),
            Scene(name: "charging-bar", outline: Self.working, alert: .sample(.charging), look: .bar),
            Scene(name: "all", outline: Self.working, reading: volume(0.4), peek: peek, alert: .heat(nil, isThrottled: true)),
            Scene(name: "monitor-low", cutout: 0, alert: .sample(.lowBattery)),
            Scene(name: "open-disk", outline: solidPanel, alert: .sample(.disk)),
            Scene(name: "open-glass-charging", outline: Self.glassPanel, alert: .sample(.charging)),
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

    /// Drawn as it moves: out of a lopsided notch, then with a finish on top.
    @Test
    func itGrowsOutOfTheNotch() async throws {
        let gauge = NotchGauge(), contents = NotchDropPresenter.Contents()
        gauge.linger = .seconds(60)
        let host = NSHostingView(rootView: ZStack(alignment: .top) {
            Color.teal
            NotchDropSurface(gauge: gauge, alerts: NotchAlerts(), contents: contents, outline: { Self.working }, cutout: 200, bareHeight: 32, earRadius: 6)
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
            // Between the icon and the dial, where nothing else is drawn.
            let scale = bitmap.pixelsHigh / 160, x = (350 - 88) * scale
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
        func settles(at wanted: ClosedRange<Int>) async throws -> Bool {
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(50))
                if wanted.contains(try reach()) { return true }
            }
            return false
        }

        #expect(try reach() <= 32)
        gauge.show(.init(kind: .volume, level: 0.4))
        contents.preview(level: true, peek: nil)
        try moves(through: 36...74, "it grows, and isn't just there")
        #expect(try await settles(at: 79...81))
        // A press gives a little.
        gauge.show(.init(kind: .volume, level: 0.65))
        try moves(through: 82...88)
        #expect(try await settles(at: 79...81))
        contents.preview(level: true, peek: FinishedPeek(sessionID: "a", title: "Codex finished", detail: "Edited 4 files"))
        try moves(through: 84...132)
        #expect(try await settles(at: 137...139))
        contents.preview(level: false, peek: nil)
        try moves(through: 40...130)
        #expect(try await settles(at: 0...32))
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
        let glass = AppModel().glassSettings
        try renderToolView(VStack(spacing: 12) {
            ForEach([IslandAppearanceDisplayProfile.notch, .topBar], id: \.self) { profile in
                PersonalizationPreviewStage(
                    preferences: IslandAppearancePreferences(), profile: profile, glassSettings: glass,
                    phase: .finished, phaseStartedAt: .now, finishHop: nil, isAutoCycling: true, lang: .shared
                )
                .frame(height: PersonalizationPreviewStage.height)
            }
        }, name: "preview-finished", width: 640, settles: 0.9)
    }

    @Test
    func theDialsUpClose() throws {
        func row(_ kind: NotchGauge.Reading.Kind, _ level: Double, _ look: NotchLevelLook, squish: CGFloat = 0, muted: Bool = false) -> some View {
            NotchLevelRow(
                reading: .init(kind: kind, level: level, isMuted: muted), give: LevelGive(squish: squish)
            )
            .environment(\.levelLook, look)
            .scaleEffect(2)
            .frame(width: NotchLevelRow.width * 2, height: NotchLevelRow.height * 2)
        }
        // Not the usual way: that one leaves blurs out, and the glow is one.
        try renderBlurred(HStack(spacing: 40) {
            ForEach(NotchLevelLook.allCases, id: \.self) { look in
                VStack(spacing: 4) {
                    row(.brightness, 0.75, look)
                    row(.brightness, 0.12, look)
                    row(.volume, 0.5, look)
                    row(.volume, 0.64, look, squish: 1)
                    row(.volume, 1, look)
                    row(.volume, 0.4, look, muted: true)
                }
            }
        }.padding(30).frame(width: 1180).background(.black), name: "dials")
    }

    /// Every bar and ring in the app, both ways.
    @Test
    func theBarsAndRings() throws {
        let tints = [IslandDesignPalette.Status.completed, IslandDesignPalette.Status.running, IslandDesignPalette.Status.waitingAggregate]
        let sheet = HStack(alignment: .top, spacing: 40) {
            ForEach(NotchLevelLook.allCases, id: \.self) { look in
                VStack(alignment: .leading, spacing: 14) {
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
                .environment(\.levelLook, look)
            }
        }
        try renderBlurred(sheet.padding(30).background(.black), name: "bars")
    }

    @Test
    func theLookIsKept() throws {
        let defaults = try #require(UserDefaults(suiteName: "level-look-\(UUID().uuidString)"))
        #expect(NotchLevelLook.saved(in: defaults) == .dial)
        NotchLevelLook.bar.save(in: defaults)
        #expect(NotchLevelLook.saved(in: defaults) == .bar)
    }

    /// What's lit and what isn't never share a tick, and none is left out but
    /// the one the needle is on.
    @Test
    func theNeedleDividesTheTicks() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 8)
        func count(_ level: Double, _ side: DialTicks.Side) -> Int {
            var ticks = 0
            ScaleTicks(from: 0, to: 1, level: level, side: side, give: 0).path(in: rect).forEach { if case .move = $0 { ticks += 1 } }
            return ticks
        }
        let all = count(0, .above)
        #expect(all > 20)
        #expect(count(0, .below) == 0)
        #expect(count(1, .above) == 0)
        for level in stride(from: 0.05, through: 1, by: 0.05) {
            #expect((all - 1...all).contains(count(level, .below) + count(level, .above)), "\(level)")
        }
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
