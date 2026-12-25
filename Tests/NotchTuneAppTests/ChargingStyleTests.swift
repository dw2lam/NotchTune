import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The charger's other two looks, and every popup on a screen without a notch.
@MainActor
struct ChargingStyleTests {
    private static let wings = PopupLayout.wings(cutout: 200, top: 32)
    private static let looks: [ChargingStyle.Look] = [.oneLine, .twoLines]

    @Test
    func itStaysAsItWasUntilPicked() throws {
        let name = "ChargingStyleTests", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ChargingStyle.saved(in: defaults) == ChargingStyle(look: .meter, glow: .soft) && ChargingStyle.Look.allCases.first == .meter)
        let picked = ChargingStyle(look: .oneLine, glow: .strong)
        picked.save(in: defaults)
        #expect(ChargingStyle.saved(in: defaults) == picked)
        defaults.set("gone", forKey: "island.chargingLook")
        #expect(ChargingStyle.saved(in: defaults).look == .meter)
        #expect(ChargingStyle.Glow.allCases.map(\.strength) == ChargingStyle.Glow.allCases.map(\.strength).sorted())
    }

    @Test
    func whatItSaysBesideTheCutout() {
        #expect(SystemAlert.sample(.charging).brief == ("Fast charging", "Full in 48m"))
        #expect(SystemAlert.sample(.charged).brief == ("Battery full", "You can unplug"))
        var battery = BatteryReading(
            percent: 40, isCharging: false, isPluggedIn: true,
            health: BatteryHealth(fullChargeCapacity: 5439, designCapacity: 6249, condition: .normal, adapterWatts: 100)
        )
        // Just in: macOS hasn't started, and the time is the app's own guess.
        let first = SystemAlert.charging(battery, power: nil).brief
        #expect(first.first == "Charging" && first.second?.hasPrefix("Full in 1h") == true, "\(first)")
        #expect(SystemAlert.charging(battery, power: nil, isSettled: true).brief == ("Plugged in", "Not charging"))
        battery.percent = 100
        #expect(SystemAlert.charging(battery, power: nil).brief == ("Plugged in", "Battery full"))
    }

    /// Nothing in the notch jumps: it's as wide for one of its words as for
    /// the next, and as macOS's own estimate replaces the first guess.
    @Test
    func itKeepsItsSize() {
        func size(_ detail: String?, _ title: String, _ look: ChargingStyle.Look, _ layout: PopupLayout) -> PopupSize {
            var alert = SystemAlert.sample(.charging)
            (alert.detail, alert.title) = (detail, title)
            return SystemAlertRow.size(for: alert, in: layout, charging: look)
        }
        let room = NotchDropSurface.room(for: nil, bareHeight: 38)
        for look in Self.looks {
            for layout in [Self.wings, .wings(cutout: 230, top: 38), .row] {
                let usual = size("Full in 48m", "Charging", look, layout)
                for (detail, title) in [(nil, "Charger connected"), ("Full in about 5m", "Fast charging"), ("Full in 2h 40m", "Slow charging")] {
                    #expect(size(detail, title, look, layout) == usual, "\(look) \(title)")
                }
                #expect(usual.width + NotchDropPresenter.margin <= room.width && usual.height <= NotchClass.notice.reach)
            }
            // Smaller than the meter where there's no cutout to go around.
            let own = SystemAlertRow.size(for: .sample(.charging), in: .row, charging: look)
            #expect(own.width < SystemAlertRow.size(for: .sample(.charging), in: .row).width)
        }
        // Flat: all but nothing below the notch.
        #expect(SystemAlertRow.size(for: .sample(.charging), in: Self.wings, charging: .oneLine).height == 1)
        // The others keep their meter.
        #expect(SystemAlertRow.size(for: .sample(.disk), in: .row, charging: .oneLine) == SystemAlertRow.size(for: .sample(.disk), in: .row))
    }

    @Test
    func itsMotion() {
        #expect(ChargeMotion.turn(at: 1.8) == 0 && ChargeMotion.turn(at: 2.4) == 1 && ChargeMotion.turn(at: AlertMotion.still) == 1)
        #expect(ChargeMotion.breath(140) < ChargeMotion.breath(20) && ChargeMotion.breath(500) == ChargeMotion.breath(140))
        for time in stride(from: 0.0, through: 8, by: 0.05) { #expect((0...1).contains(ChargeMotion.light(at: time, .sample(.charging)))) }
        #expect(ChargeMotion.light(at: 3, .sample(.charged)) == 1)
    }

    /// The real surface, off screen: flat beside the cutout and lit around
    /// it, and joined to the top of a screen without one, where the closed
    /// notch may be glass.
    @Test
    func itComesOutOfEveryNotch() async throws {
        let pill = NotchOutline(left: 70, right: 70, height: 24, radius: 12)
        for (name, outline, cutout, look) in [
            ("cutout", nil, 200, .oneLine), ("cutout-two", nil, 200, .twoLines), ("pill", pill, 0, .oneLine), ("top", nil, 0, .twoLines),
        ] as [(String, NotchOutline?, CGFloat, ChargingStyle.Look)] {
            let alerts = NotchAlerts(), contents = NotchDropPresenter.Contents(), size = CGSize(width: 640, height: 140)
            alerts.canShow = { _ in true }
            let host = NSHostingView(rootView: ZStack(alignment: .top) {
                Color.blue
                NotchDropSurface(
                    gauge: NotchGauge(), alerts: alerts, contents: contents, outline: { outline }, charging: { ChargingStyle(look: look, glow: .strong) },
                    cutout: cutout, bareHeight: cutout > 0 ? 32 : 0, earRadius: 6
                )
            }.frame(width: size.width, height: size.height))
            let window = NSWindow(
                contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.setFrameSize(size)
            defer { window.close() }
            var alert = SystemAlert.sample(.charging)
            alert.seconds = 300
            alerts.show(alert)
            contents.preview(level: false, peek: nil, alert: true)

            func picture() throws -> NSBitmapImageRep {
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                return bitmap
            }
            let own = SystemAlertRow.size(for: alert, in: .around(cutout, top: 32), charging: look), left = 320 - own.width / 2
            var seen = (isBlack: false, bolt: 0, words: 0)
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(80))
                let bitmap = try picture(), scale = CGFloat(bitmap.pixelsHigh) / size.height
                func color(_ x: CGFloat, _ y: CGFloat) -> NSColor { bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB) ?? .clear }
                // Black from the very top of the screen: nothing floats.
                seen.isBlack = color(left + 8, 1).blueComponent < 0.1 && color(640 - left - 8, 1).blueComponent < 0.1
                let spots = stride(from: CGFloat(6), to: 27, by: 0.5).flatMap { y in stride(from: left + 10, to: left + 110, by: 0.5).map { ($0, y) } }
                seen.bolt = spots.filter { $0.0 < left + 30 && color($0.0, $0.1).greenComponent > color($0.0, $0.1).blueComponent + 0.15 }.count
                seen.words = spots.filter { $0.0 > left + 32 && color($0.0, $0.1).redComponent > 0.6 }.count
                if seen.isBlack, seen.bolt > 20, seen.words > 40 {
                    if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_TOOLS_RENDER_DIR"] {
                        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(directory)/charge-real-\(name).png"))
                    }
                    break
                }
            }
            #expect(seen.isBlack && seen.bolt > 20 && seen.words > 40, "\(name): \(seen)")
            // Then the light, under the middle of it.
            var green = 0.0
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(80))
                let bitmap = try picture(), scale = CGFloat(bitmap.pixelsHigh) / size.height
                let color = bitmap.colorAt(x: Int(320 * scale), y: Int((own.height + (cutout > 0 ? 32 : 0) + 3) * scale))?.usingColorSpace(.deviceRGB)
                green = max(green, Double((color?.greenComponent ?? 0) - (color?.blueComponent ?? 1)))
                if green > 0 {
                    if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_TOOLS_RENDER_DIR"], alerts.isShown {
                        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(directory)/charge-lit-\(name).png"))
                    }
                    break
                }
            }
            #expect(green > 0, "\(name): no light")
        }
    }

    // MARK: Pictures

    /// Out of the top of a screen, as `NotchDropSurface` has it: with the
    /// cutout, or without.
    private func scene(
        _ name: String, _ size: PopupSize, cutout: CGFloat = 0, glow: ChargingStyle.Glow = .none, alert: SystemAlert = .sample(.charging),
        time: Double = 1.6, dark: Bool = true, @ViewBuilder _ content: () -> some View
    ) -> some View {
        let height: CGFloat = cutout > 0 ? 32 : 0
        let shape = NotchDropShape(
            join: .closed, left: size.width / 2, right: size.width / 2, height: height, radius: 15, drop: size.height, ear: 6
        )
        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .top) {
                (dark ? Color(red: 0.11, green: 0.14, blue: 0.19) : Color(red: 0.62, green: 0.71, blue: 0.78))
                Rectangle().fill(.white.opacity(dark ? 0.05 : 0.35)).frame(height: cutout > 0 ? 32 : 24)
                shape.fill(.black)
                    .overlay(alignment: .top) { content() }
                    .clipShape(shape)
                    .background {
                        if glow != .none {
                            ChargeHalo(shape: shape, size: CGSize(width: size.width, height: size.height + height), strength: glow.strength, alert: alert, time: time)
                        }
                    }
                if cutout > 0 {
                    UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(Color(white: 0.09)).frame(width: cutout, height: 31)
                }
            }
            .frame(width: 540, height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.75))
        }
    }

    private func charging(
        _ name: String, _ look: ChargingStyle.Look, _ time: Double, cutout: CGFloat = 0, glow: ChargingStyle.Glow = .soft, dark: Bool = true,
        kind: SystemAlert.Kind = .charging
    ) -> some View {
        let layout: PopupLayout = .around(cutout, top: 32), alert = SystemAlert.sample(kind)
        return scene(
            name, SystemAlertRow.size(for: alert, in: layout, charging: look), cutout: cutout, glow: look == .meter ? .none : glow, alert: alert, time: time, dark: dark
        ) { SystemAlertRow(alert: alert, layout: layout, time: time, charging: look) }
    }

    @Test
    func renders() throws {
        try render(Grid(horizontalSpacing: 16, verticalSpacing: 16) {
            GridRow { charging("Dial, as it is now", .meter, 2, cutout: 200); charging("Dial, on a light desktop", .meter, 2, cutout: 200, dark: false) }
            GridRow { charging("One line, first", .oneLine, 1.5, cutout: 200); charging("One line, then", .oneLine, 3, cutout: 200) }
            GridRow { charging("Two lines", .twoLines, 1.6, cutout: 200); charging("Two lines, on a light desktop", .twoLines, 1.6, cutout: 200, dark: false) }
            GridRow { charging("Faint glow", .oneLine, 1.5, cutout: 200, glow: .faint); charging("Strong glow", .oneLine, 1.5, cutout: 200, glow: .strong) }
            GridRow { charging("Battery full, one line", .oneLine, 1.5, cutout: 200, kind: .charged); charging("Battery full, two lines", .twoLines, 1.5, cutout: 200, kind: .charged) }
        }, name: "charging-looks")
    }

    @Test
    func rendersWithoutANotch() throws {
        func level(_ name: String, _ kind: NotchGauge.Reading.Kind, _ level: Double, _ look: NotchLevelLook, monitor: String? = nil, dark: Bool = true) -> some View {
            let reading = NotchGauge.Reading(kind: kind, level: level, name: monitor)
            return scene(name, NotchLevelRow.size(for: reading, in: .row), dark: dark) { NotchLevelRow(reading: reading).environment(\.levelLook, look) }
        }
        func alert(_ name: String, _ kind: SystemAlert.Kind, dark: Bool = true) -> some View { charging(name, .meter, 1.1, dark: dark, kind: kind) }
        let peek = FinishedPeek(sessionID: "a", title: "Codex finished", detail: "Edited 4 files · Tests passed · 3m 12s")
        try render(Grid(horizontalSpacing: 16, verticalSpacing: 16) {
            GridRow { level("Brightness", .brightness, 0.7, .dial); level("Volume, plush bar", .volume, 0.55, .bar, dark: false) }
            GridRow { level("Brightness of a monitor by name", .brightness, 0.4, .dial, monitor: "Studio Display"); charging("Charging, dial", .meter, 2) }
            GridRow { charging("Charging, one line, first", .oneLine, 1.5); charging("Charging, one line, then", .oneLine, 3) }
            GridRow { charging("Charging, two lines", .twoLines, 1.6); charging("Charging, two lines, light desktop", .twoLines, 1.6, dark: false) }
            GridRow { alert("Battery low", .lowBattery); alert("Disk nearly full", .disk, dark: false) }
            GridRow {
                alert("Hot CPU", .heat)
                scene("An agent finished", FinishedPeekRow.size(for: peek, in: .row)) { FinishedPeekRow(peek: peek) }
            }
        }, name: "no-notch")
    }

    /// `ImageRenderer`, since the usual way leaves blurs out.
    private func render(_ view: some View, name: String) throws {
        let renderer = ImageRenderer(content: view.padding(20).background(Color(white: 0.07)).environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        guard let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_TOOLS_RENDER_DIR"] else { return }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
