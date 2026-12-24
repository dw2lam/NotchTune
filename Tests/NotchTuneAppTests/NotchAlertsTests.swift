import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct NotchAlertsTests {
    private func alerts(_ canShow: @escaping (SystemAlert) -> Bool = { _ in true }) -> NotchAlerts {
        let alerts = NotchAlerts()
        alerts.canShow = canShow
        return alerts
    }

    private func short(_ kind: SystemAlert.Kind) -> SystemAlert {
        var alert = SystemAlert.sample(kind)
        alert.seconds = 0.05
        return alert
    }

    @Test
    func oneAfterTheOther() async {
        let alerts = alerts()
        var presented: [SystemAlert.Kind] = [], dismissed = 0
        alerts.onPresent = { presented.append(alerts.current!.kind) }
        alerts.onDismiss = { dismissed += 1 }
        alerts.show(short(.disk))
        alerts.show(short(.cpu))
        alerts.show(short(.cpu))
        #expect(alerts.current?.kind == .disk && alerts.isShown && alerts.waiting.count == 1)
        await waitUntilTrue { dismissed == 2 }
        #expect(presented == [.disk, .cpu] && alerts.current == nil && !alerts.isShown)
    }

    @Test
    func theChargerAnswersALowBattery() {
        let alerts = alerts()
        alerts.show(.sample(.lowBattery))
        alerts.show(.sample(.charging))
        #expect(alerts.current?.kind == .charging && alerts.count == 2 && alerts.waiting.isEmpty)
        // New figures don't start it over; those of something else are no news.
        var more = SystemAlert.sample(.charging)
        more.figure = .init(value: 96, unit: " W")
        alerts.update(more)
        alerts.update(.sample(.cpu))
        #expect(alerts.current == more && alerts.count == 2)
    }

    @Test
    func aWarningWaitsAndAChargerDoesnt() {
        var isFilm = true
        let alerts = alerts { _ in !isFilm }
        alerts.show(.sample(.charging))
        alerts.show(.sample(.lowBattery))
        alerts.show(.sample(.disk))
        #expect(alerts.current == nil && alerts.waiting.map(\.kind) == [.lowBattery, .disk])
        alerts.withdraw(.lowBattery)
        isFilm = false
        alerts.showNext()
        #expect(alerts.current?.kind == .disk && alerts.waiting.isEmpty)
        // Two disks are two things to say.
        var other = SystemAlert.sample(.disk)
        other.subject = "/Volumes/Backup"
        alerts.show(other)
        #expect(alerts.waiting == [other])
        alerts.clear()
        #expect(alerts.waiting.isEmpty)
    }

    @Test
    func itStaysUnderThePointer() async {
        let alerts = alerts()
        alerts.show(short(.memory))
        alerts.hold(true)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(alerts.isShown)
        alerts.hide()
        await waitUntilTrue { alerts.current == nil }
        alerts.hold(false)
        #expect(!alerts.isShown)
    }

    // MARK: Charging

    @Test
    func howLongACharge() {
        // A 14-inch Pro on 100 W, busy with little.
        let quiet = BatteryPower(systemWatts: 12)
        func minutes(_ percent: Int, _ watts: Double?, _ power: BatteryPower?, capacity: Int? = 5439) -> Int? {
            ChargeEstimate.minutes(percent: percent, fullCapacity: capacity, adapterWatts: watts, power: power)
        }
        #expect((80...110).contains(minutes(14, 100, quiet) ?? 0))
        #expect((25...45).contains(minutes(85, 100, quiet) ?? 0))
        // The trickle of its first seconds says nothing; a real current does.
        #expect(minutes(14, 100, BatteryPower(systemWatts: 12, batteryWatts: 0.3)) == minutes(14, 100, quiet))
        #expect(minutes(14, 100, BatteryPower(systemWatts: 12, batteryWatts: 30))! > minutes(14, 100, quiet)!)
        // Less is slower, and all of it used up is no answer.
        #expect(minutes(14, 45, quiet)! > minutes(14, 100, quiet)!)
        #expect(minutes(14, 30, BatteryPower(systemWatts: 40)) == nil)
        #expect(minutes(14, nil, nil) == nil && minutes(14, 100, quiet, capacity: nil) == nil && minutes(100, 100, quiet) == nil)
        for (first, next) in zip(0..<99, 1..<100) { #expect(minutes(first, 60, quiet)! >= minutes(next, 60, quiet)!) }
        #expect([3, 42, 58, 64, 87].map(ChargeEstimate.rounded) == [5, 40, 60, 60, 90])
    }

    @Test
    func howFastACharger() {
        // Apple's fast ones: 67 W and up for an Air, 96 W for a 14-inch, 140 W for a 16-inch.
        for (watts, capacity) in [(67.0, 4563), (96, 6249), (140, 8579)] {
            #expect(ChargeEstimate.pace(watts: watts, designCapacity: capacity) == .fast)
        }
        #expect(ChargeEstimate.pace(watts: 35, designCapacity: 4563) == .normal && ChargeEstimate.pace(watts: 96, designCapacity: 8579) == .normal)
        #expect(ChargeEstimate.pace(watts: 20, designCapacity: 6249) == .slow && ChargeEstimate.pace(watts: 5, designCapacity: nil) == .normal)
    }

    @Test
    func whatAChargerSays() {
        var battery = BatteryReading(
            percent: 40, isCharging: true, isPluggedIn: true,
            health: BatteryHealth(fullChargeCapacity: 5439, designCapacity: 6249, condition: .normal, adapterWatts: 100)
        )
        let guess = SystemAlert.charging(battery, power: BatteryPower(systemWatts: 12))
        #expect(guess.title == "Fast charging" && guess.figure?.text == "100 W" && guess.note == "40%" && guess.isFlowing)
        #expect(guess.detail?.hasPrefix("Full in about 1h") == true, "\(guess.detail ?? "")")
        battery.minutesRemaining = 71
        #expect(SystemAlert.charging(battery, power: nil).detail == "Full in 1h 11m", "macOS's own, once it has one")
        // Held at its limit: it says so once macOS has had the time to start.
        (battery.isCharging, battery.minutesRemaining) = (false, nil)
        #expect(SystemAlert.charging(battery, power: nil).isFlowing)
        let held = SystemAlert.charging(battery, power: nil, isSettled: true)
        #expect(!held.isFlowing && held.title == "Charger connected" && held.detail == "The battery isn't charging right now")
        // A charger that doesn't say what it is: what comes in, or the level.
        battery.health?.adapterWatts = nil
        #expect(SystemAlert.charging(battery, power: BatteryPower(inputWatts: 61.4)).figure?.text == "61 W")
        let silent = SystemAlert.charging(battery, power: nil)
        #expect(silent.figure?.text == "40%" && silent.note == nil)
        battery.percent = 100
        let full = SystemAlert.charging(battery, power: nil)
        #expect(!full.isFlowing && full.detail == "The battery is full")
    }

    // MARK: Motion

    @Test
    func itComesToRestWhereItShould() {
        for kind in SystemAlert.Kind.allCases {
            let alert = SystemAlert.sample(kind), level = alert.level ?? 0
            func motion(_ time: Double) -> AlertMotion {
                AlertMotion(kind: kind, level: level, time: time, isFlowing: alert.isFlowing, watts: alert.watts)
            }
            for time in stride(from: 0.0, through: 12, by: 0.05) {
                let moment = motion(time)
                #expect((0...1).contains(moment.shown) && (0.49...1).contains(moment.glow))
                #expect(moment.lights.allSatisfy { (-0.21...1.21).contains($0) } && (0...1).contains(moment.light(at: 0.4)))
            }
            let still = motion(AlertMotion.still)
            #expect(abs(still.shown - level) < 0.001 && still.glow == 1 && still.lights.isEmpty)
            // Its last moving frame is the still one.
            #expect(abs(motion(AlertMotion.end).shown - still.shown) < 0.005 && motion(AlertMotion.end).glow == 1)
        }
        // More watts, quicker light.
        func run(_ watts: Double) -> Double { AlertMotion(kind: .charging, level: 0.5, time: 0, watts: watts).run }
        #expect(run(140) < run(96) && run(96) < run(30) && run(500) == run(140))
    }

    @Test
    func everySymbolExists() {
        for kind in SystemAlert.Kind.allCases {
            #expect(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) != nil, "\(kind)")
        }
    }

    @Test
    func itIsNoWiderThanItsRoom() {
        let wings = PopupLayout.wings(cutout: 200, top: 32)
        let long = SystemAlert.disk(VolumeReading(
            name: "A drive with a very long name indeed, longer than most", path: "/", totalBytes: 100, availableBytes: 1, isStartupDisk: false
        ))
        let room = NotchDropSurface.room(for: nil, bareHeight: 32)
        for alert in SystemAlert.Kind.allCases.map(SystemAlert.sample) + [long] {
            for layout in [wings, .row] {
                let size = SystemAlertRow.size(for: alert, in: layout)
                #expect(room.width >= size.width + NotchDropPresenter.margin && room.height >= size.height + 32)
            }
            // The wings are as wide as each other: the cutout's in the middle.
            #expect((308...360).contains(SystemAlertRow.size(for: alert, in: wings).width))
        }
    }

    /// The charger says when it'll be full; the others what they are.
    @Test
    func whatIsUnderTheMeter() {
        let charging = SystemAlert.sample(.charging).words
        #expect(charging.first == "62%" && charging.second == "Full in 48m")
        let low = SystemAlert.sample(.lowBattery).words
        #expect(low.first == "Battery low" && low.second == "About 35m left")
        #expect(SystemAlert.heat(nil, isThrottled: false).words == ("Your Mac is hot", nil))
        #expect(SystemAlert.lowBattery(12, minutesLeft: nil).stays == NotchClass.notice.stays && SystemAlert.sample(.charging).stays == 3.6)
    }

    // MARK: Pictures

    @Test
    func renders() throws {
        func row(_ alert: SystemAlert, _ look: NotchLevelLook, _ time: Double) -> some View {
            SystemAlertRow(alert: alert, layout: .wings(cutout: 200, top: 32), time: time)
                .environment(\.levelLook, look)
                .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 21, bottomTrailingRadius: 21))
        }
        try render(HStack(alignment: .top, spacing: 14) {
            ForEach(NotchLevelLook.allCases, id: \.self) { look in
                VStack(spacing: 14) {
                    ForEach([0.12, 0.3, 0.55, 1, 1.5, 1.9, 2.3], id: \.self) { row(.sample(.charging), look, $0) }
                }
            }
        }, name: "alert-charging")
        try render(HStack(alignment: .top, spacing: 14) {
            ForEach(NotchLevelLook.allCases, id: \.self) { look in
                VStack(spacing: 14) {
                    ForEach(SystemAlert.Kind.allCases.dropFirst(), id: \.self) { row(.sample($0), look, $0 == .charged ? 1.5 : 1.1) }
                    row(.heat(nil, isThrottled: true), look, AlertMotion.still)
                }
            }
        }, name: "alerts")
    }

    /// Played for real, out of each kind of notch: the meter is there, and
    /// its light moves.
    @Test
    func itPlays() async throws {
        let working = NotchOutline(left: 306, right: 158, height: 32, radius: 16)
        let panel = NotchOutline(left: 260, right: 260, height: 100, radius: 22, isOpen: true)
        for (name, outline, look) in [
            ("bare", nil, NotchLevelLook.dial), ("working", working, .bar), ("open", panel, .dial),
        ] as [(String, NotchOutline?, NotchLevelLook)] {
            let alerts = alerts(), contents = NotchDropPresenter.Contents(), size = CGSize(width: 640, height: 210)
            let host = NSHostingView(rootView: ZStack(alignment: .top) {
                Color.blue
                NotchDropSurface(
                    gauge: NotchGauge(), alerts: alerts, contents: contents, outline: { outline }, look: { look }, cutout: 200, bareHeight: 32,
                    earRadius: 6
                )
            }.frame(width: size.width, height: size.height))
            let window = NSWindow(
                contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.setFrameSize(size)
            defer { window.close() }

            var frames: [NSImage] = []
            /// How green each column of the meter's line is.
            func meter() throws -> [Int] {
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = NSImage(size: size)
                image.addRepresentation(bitmap)
                frames.append(image)
                let scale = bitmap.pixelsHigh / Int(size.height), y = (outline?.isOpen == true ? 100 + 15 : 32 + 10) * scale
                return stride(from: 230 * scale, to: 410 * scale, by: 1).compactMap { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return nil }
                    return color.greenComponent > 0.4 && color.greenComponent > color.blueComponent * 1.05 ? x : nil
                }
            }
            // Longer than a busy Mac takes over the frames.
            var alert = SystemAlert.sample(.charging)
            alert.seconds = 300
            alerts.show(alert)
            contents.preview(level: false, peek: nil, alert: true)
            var lines: Set<[Int]> = [], last: [Int] = []
            for _ in 0..<150 {
                try await Task.sleep(for: .milliseconds(80))
                last = try meter()
                lines.insert(last)
                if frames.count >= 30, last.count > 40, lines.count > 6 { break }
            }
            #expect(last.count > 40, "\(name): the meter isn't there")
            #expect(lines.count > 6, "\(name): it doesn't move")
            try renderToolView(LazyVGrid(columns: [GridItem(), GridItem(), GridItem(), GridItem()], spacing: 4) {
                ForEach(Array(frames.enumerated()).filter { $0.offset % 2 == 0 }.prefix(16), id: \.offset) { _, frame in
                    Image(nsImage: frame).resizable().aspectRatio(contentMode: .fit)
                }
            }, name: "alert-frames-\(name)", width: 1400)
        }
    }

    /// `ImageRenderer`, since the usual way leaves blurs out.
    private func render(_ view: some View, name: String) throws {
        let renderer = ImageRenderer(content: view.padding(20).background(Color(white: 0.16)).environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        guard let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_TOOLS_RENDER_DIR"] else { return }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
