import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The short loops on top of an update's notes, NotchTune's and DotStudio's:
/// the notch's own views, frame by frame, over DotStudio's own scenes. In
/// `NOTCHTUNE_FILM_DIR`, `in` holds the pictures `SiteCaptureTests.films`
/// takes, without the notch's ears, and two scenes as numbered frames (`a`, `b`); each
/// film's frames go in a folder of its own, 30 a second.
@MainActor
@Suite(.enabled(if: WhatsNewFilm.folder != nil))
struct WhatsNewFilmTests {
    @Test func dials() throws { try film("notchtune", seconds: DialFilm.length) { DialFilm(time: $0, set: $1) } }
    @Test func hand() throws { try film("hand", seconds: HandFilm.length) { HandFilm(time: $0, set: $1) } }
    @Test func dotStudio() throws { try film("dotstudio", seconds: DotStudioFilm.length) { DotStudioFilm(time: $0, set: $1) } }

    private func film(_ name: String, seconds: Double, _ content: (Double, FilmSet) -> some View) throws {
        let folder = try #require(WhatsNewFilm.folder), out = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let set = try #require(FilmSet(folder.appendingPathComponent("in", isDirectory: true)))
        for frame in 0..<Int((seconds * 30).rounded()) where frame % WhatsNewFilm.parts == WhatsNewFilm.part {
            try autoreleasepool {
                let renderer = ImageRenderer(content: content(Double(frame) / 30, set).environment(\.colorScheme, .dark))
                renderer.scale = 1280 / WhatsNewFilm.size.width
                let image = try #require(renderer.cgImage)
                try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    .write(to: out.appendingPathComponent(String(format: "f%04d.png", frame)))
            }
        }
    }
}

enum WhatsNewFilm {
    private static let environment = ProcessInfo.processInfo.environment
    static let folder = environment["NOTCHTUNE_FILM_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    /// Several runs can share the frames: every `parts`th, from `part` on.
    static let parts = max(1, environment["NOTCHTUNE_FILM_PARTS"].flatMap(Int.init) ?? 1)
    static let part = environment["NOTCHTUNE_FILM_PART"].flatMap(Int.init) ?? 0
    static let size = CGSize(width: 960, height: 600)

    /// Where a spring let go at `start` is by `time`: 0 before it, 1 after.
    static func spring(_ time: Double, from start: Double, response: Double = 0.42, damping: Double = 0.78) -> Double {
        time <= start ? 0 : Spring(response: response, dampingRatio: damping).value(target: 1.0, time: time - start)
    }

    static func mix(_ a: Double, _ b: Double, _ share: Double) -> Double { a + (b - a) * share }
}

/// What the films are made of.
@MainActor
struct FilmSet {
    let first, second, paused, tools: NSImage
    private let folder: URL

    init?(_ folder: URL) {
        func picture(_ name: String) -> NSImage? {
            guard let image = NSImage(contentsOf: folder.appendingPathComponent("\(name).png")), let rep = image.representations.first else { return nil }
            // Taken at two pixels a point.
            image.size = CGSize(width: rep.pixelsWide / 2, height: rep.pixelsHigh / 2)
            return image
        }
        guard let first = picture("film-0"), let second = picture("film-1"), let paused = picture("film-1-paused"),
              let tools = picture("film-tools") else { return nil }
        (self.first, self.second, self.paused, self.tools) = (first, second, paused, tools)
        self.folder = folder
    }

    /// Scene `a` or `b`, so many seconds in.
    func scene(_ name: String, at seconds: Double) -> some View {
        let url = folder.appendingPathComponent(String(format: "\(name)/%04d.png", max(0, Int((seconds * 30).rounded()))))
        return Image(nsImage: NSImage(contentsOf: url) ?? NSImage()).resizable().frame(width: WhatsNewFilm.size.width, height: WhatsNewFilm.size.height)
    }
}

/// A desktop with a menu bar, and the notch on it.
private struct FilmDesktop<Wallpaper: View, Notch: View>: View {
    /// How much of DotStudio's own icon is there.
    var icon: Double = 0
    /// How much of the menu bar is, less of it up close.
    var bar: Double = 1
    @ViewBuilder let wallpaper: Wallpaper
    @ViewBuilder let notch: Notch

    var body: some View {
        ZStack(alignment: .top) {
            wallpaper
            HStack(spacing: 15) {
                Image(systemName: "apple.logo").font(.system(size: 14))
                Text("Finder").fontWeight(.semibold)
                Text("File")
                Text("Edit")
                Text("View")
                Spacer()
                Image(systemName: "circle.hexagongrid.fill").font(.system(size: 14))
                    .opacity(icon).scaleEffect(0.6 + 0.4 * icon).frame(width: 20 * icon)
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text("9:41 AM").monospacedDigit()
            }
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 2)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .opacity(bar)
            notch
        }
        .frame(width: WhatsNewFilm.size.width, height: WhatsNewFilm.size.height, alignment: .top)
        .clipped()
    }
}

/// The notch opening onto what's in it.
private struct FilmIsland<Content: View>: View {
    let open: Double
    let size: CGSize
    @ViewBuilder let content: Content

    var body: some View {
        let width = WhatsNewFilm.mix(180, size.width, open), height = WhatsNewFilm.mix(32, size.height, open)
        let radius = WhatsNewFilm.mix(10, 26, min(1, open))
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous)
        shape.fill(.black)
            .overlay(alignment: .top) {
                content
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .opacity(max(0, min(1, open * 2 - 1)))
                    .scaleEffect(0.94 + 0.06 * open, anchor: .top)
                    .fixedSize()
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.4 * max(0, open)), radius: 18, y: 8)
            .frame(width: max(0, width), height: max(0, height))
    }
}

/// Goes from place to place, and presses there.
private struct FilmPointer: View {
    let time: Double
    let stops: [(arrives: Double, at: CGPoint, presses: Bool)]
    let shows: ClosedRange<Double>

    var body: some View {
        var place = stops[0].at
        for (last, stop) in zip(stops, stops.dropFirst()) {
            let share = WhatsNewFilm.spring(time, from: stop.arrives - 0.7, response: 0.55, damping: 1)
            if time > last.arrives { place = CGPoint(x: WhatsNewFilm.mix(last.at.x, stop.at.x, share), y: WhatsNewFilm.mix(last.at.y, stop.at.y, share)) }
        }
        let isDown = stops.contains { $0.presses && time > $0.arrives + 0.1 && time < $0.arrives + 0.24 }
        let shown = min(1, max(0, (time - shows.lowerBound) * 5)) * min(1, max(0, (shows.upperBound - time) * 5))
        return FilmArrow(place: place, isDown: isDown).opacity(shown)
    }
}

private struct FilmArrow: View {
    let place: CGPoint
    let isDown: Bool

    var body: some View {
        Arrow().fill(.black)
            .overlay { Arrow().stroke(.white, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round)) }
            .frame(width: 17, height: 25)
            .scaleEffect(isDown ? 0.84 : 1, anchor: .topLeading)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .offset(x: place.x, y: place.y)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// What hangs from the closed notch, `out` of the way out.
private struct FilmDrop<Row: View>: View {
    static var layout: PopupLayout { .wings(cutout: 180, top: 32) }

    let out: Double
    let size: PopupSize
    @ViewBuilder let row: Row

    var body: some View {
        let half = WhatsNewFilm.mix(90, size.width / 2, min(1, out))
        let shape = NotchDropShape(join: .closed, left: half, right: half, height: 32, radius: 10, drop: size.height * out, ear: 6)
        ZStack(alignment: .top) {
            shape.fill(.black)
            row
                .opacity(max(0, min(1, out * 1.4 - 0.4)))
            UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(.black).frame(width: 180, height: 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(shape)
    }
}

@MainActor private let filmLevel = NotchLevelRow.size(for: .init(kind: .volume, level: 1), in: FilmDrop<EmptyView>.layout)

private struct Arrow: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.addLines([(0, 0), (0, 0.83), (0.27, 0.65), (0.45, 1), (0.65, 0.93), (0.48, 0.59), (0.98, 0.59)].map {
                CGPoint(x: $0.0 * rect.width, y: $0.1 * rect.height)
            })
            path.closeSubpath()
        }
    }
}

/// Its tab opens as its icon goes; another style, paused, and the first again.
private struct DotStudioFilm: View {
    static let length = 10.6
    private static let opens = 0.9, second = 3.4, pauses = 6.2, first = 8.2, closes = 9.7

    let time: Double
    let set: FilmSet

    private func spring(_ start: Double, _ response: Double = 0.42) -> Double { WhatsNewFilm.spring(time, from: start, response: response) }
    /// 0 to 1 over a moment.
    private func ramp(_ start: Double, _ seconds: Double) -> Double {
        let share = min(1, max(0, (time - start) / seconds))
        return share * share * (3 - 2 * share)
    }

    var body: some View {
        let size = set.first.size, left = (WhatsNewFilm.size.width - size.width) / 2
        let isSecond = ramp(Self.second + 0.25, 0.8) - ramp(Self.first + 0.25, 0.8)
        FilmDesktop(icon: 1 - ramp(Self.opens + 0.2, 0.35) + ramp(Self.closes + 0.35, 0.35)) {
            ZStack {
                // The loop goes on where it began.
                set.scene("a", at: 3 + (time > 6 ? time - Self.length : time))
                if isSecond > 0 { set.scene("b", at: 1 + min(time, Self.pauses + 0.2) - Self.second).opacity(isSecond) }
            }
        } notch: {
            FilmIsland(open: spring(Self.opens) - spring(Self.closes), size: size) {
                ZStack {
                    Image(nsImage: set.first)
                    Image(nsImage: set.second).opacity(ramp(Self.second + 0.2, 0.12) - ramp(Self.first + 0.2, 0.12))
                    Image(nsImage: set.paused).opacity(ramp(Self.pauses + 0.2, 0.15) - ramp(Self.first + 0.2, 0.2))
                }
            }
        }
        .overlay {
            FilmPointer(time: time, stops: [
                (0, CGPoint(x: left + 560, y: 560), false),
                (Self.second, FilmPlaces.second.moved(by: left), true),
                (Self.pauses, FilmPlaces.pause.moved(by: left), true),
                (Self.first, FilmPlaces.first.moved(by: left), true),
                (Self.closes, CGPoint(x: left + 560, y: 560), false),
            ], shows: 1.6...9.9)
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Where things are in the pictures of the tab.
private enum FilmPlaces {
    static let first = CGPoint(x: 173, y: 346), second = CGPoint(x: 395, y: 346), pause = CGPoint(x: 328, y: 243)
}

private extension CGPoint {
    func moved(by x: CGFloat) -> CGPoint { CGPoint(x: self.x + x, y: y) }
}

/// Two presses of a key, then a hand takes over: brightness on the dial, and
/// volume on the plush bar. A ring for each step that's felt.
private struct HandFilm: View {
    static let length = 9.8

    /// One level, from the key to the hand letting go.
    @MainActor
    private struct Take {
        let kind: NotchGauge.Reading.Kind, look: NotchLevelLook
        let starts: Double, level: Double, from: CGFloat, to: CGFloat

        /// Where the row starts on the desktop.
        static let left = (WhatsNewFilm.size.width - filmLevel.width) / 2
        var arrives: Double { starts + 1.7 }
        var turns: Double { arrives + 0.25 }
        var lets: Double { turns + 1.45 }
        var ends: Double { lets + 0.65 }
        var pressed: Double { level + 2.0 / 16 }

        func x(at time: Double) -> CGFloat {
            let share = min(1, max(0, (time - turns) / (lets - turns)))
            return WhatsNewFilm.mix(from, to, share * share * (3 - 2 * share))
        }

        func level(at time: Double) -> Double {
            guard time > turns else {
                return level + (0..<2).reduce(0) { $0 + WhatsNewFilm.spring(time, from: starts + 0.5 + Double($1) * 0.35) } / 16
            }
            return min(1, max(0, LevelTrack(look: look, meter: NotchLevelRow.meter(in: FilmDrop<EmptyView>.layout)).dragging(pressed, from: from, to: x(at: time))))
        }

        /// When the hand passes a step, and at which level.
        var steps: [(time: Double, level: Double)] {
            stride(from: turns + 1.0 / 120, through: lets, by: 1.0 / 120).compactMap {
                let new = level(at: $0)
                return NotchHaptics.passesStep(from: level(at: $0 - 1.0 / 120), to: new) ? ($0, new) : nil
            }
        }
    }

    private static let takes = [
        Take(kind: .brightness, look: .dial, starts: 0.4, level: 0.35, from: 180, to: 110),
        Take(kind: .volume, look: .bar, starts: 5.0, level: 0.2, from: 66 + 153.4 * 0.325, to: 66 + 153.4 * 0.92),
    ]

    let time: Double
    let set: FilmSet

    private func spring(_ start: Double) -> Double { WhatsNewFilm.spring(time, from: start) }

    var body: some View {
        let take = Self.takes[time < 4.8 ? 0 : 1], first = Self.takes[0]
        let back = min(1, max(0, (time - 8.9) / 0.7)), bright = WhatsNewFilm.mix(first.level(at: min(time, first.lets)), first.level, back)
        FilmDesktop(bar: 0) {
            ZStack {
                // There and back, so the loop goes on where it began.
                set.scene("a", at: 3 + 1.6 * (1 - cos(time / Self.length * 2 * .pi)))
                Color.black.opacity(0.6 * (1 - bright))
            }
        } notch: {
            let out = max(0, min(1.04, spring(take.starts) - spring(take.ends)))
            FilmDrop(out: out, size: filmLevel) {
                NotchLevelRow(
                    reading: .init(kind: take.kind, level: take.level(at: time)), layout: FilmDrop<EmptyView>.layout,
                    give: LevelGive(squish: 0.5 * (spring(take.arrives + 0.1) - spring(take.lets)))
                )
                .environment(\.levelLook, take.look)
            }
        }
        .overlay {
            ZStack {
                rings(take)
                hand(take)
            }
        }
        .scaleEffect(1.75, anchor: .top)
        .clipped()
    }

    private func place(_ take: Take, at time: Double) -> CGPoint { CGPoint(x: Take.left + take.x(at: time), y: 47) }

    private func hand(_ take: Take) -> some View {
        let away = CGPoint(x: Take.left + 250, y: 190), on = place(take, at: time)
        let share = WhatsNewFilm.spring(time, from: take.arrives - 0.7, response: 0.55, damping: 1)
            - WhatsNewFilm.spring(time, from: take.lets + 0.15, response: 0.6, damping: 1)
        let shown = min(1, max(0, (time - take.arrives + 0.7) * 5)) * min(1, max(0, (take.lets + 0.75 - time) * 5))
        return FilmArrow(
            place: CGPoint(x: WhatsNewFilm.mix(away.x, on.x, share), y: WhatsNewFilm.mix(away.y, on.y, share)),
            isDown: time > take.arrives + 0.1 && time < take.lets
        )
        .opacity(shown)
    }

    /// As strong as the step is felt.
    private func rings(_ take: Take) -> some View {
        ForEach(Array(take.steps.enumerated()), id: \.offset) { _, step in
            let age = (time - step.time) / 0.42
            if age >= 0, age < 1 {
                let place = place(take, at: step.time), size = 10 + (14 + 22 * step.level) * (1 - pow(1 - age, 2))
                Circle()
                    .strokeBorder(.white, lineWidth: 0.8 + 1.4 * step.level)
                    .frame(width: size, height: size)
                    .opacity((0.25 + 0.55 * step.level) * (1 - age))
                    .position(place)
            }
        }
    }
}

/// Brightness, volume, a charger going in, a timer being set and counting,
/// then DotStudio's tab.
private struct DialFilm: View {
    static let length = 18.8
    private static let charges = 5.1, unplugs = 8.7
    private static let opens = 9.2, turns = 10.1, starts = 12.4, switches = 14.7, picks = 16.2, closes = 18.0

    let time: Double
    let set: FilmSet

    private func spring(_ start: Double) -> Double { WhatsNewFilm.spring(time, from: start) }
    private func ramp(_ start: Double, _ seconds: Double) -> Double { min(1, max(0, (time - start) / seconds)) }

    /// Four presses of a key.
    private func pressed(_ from: Double, _ to: Double, at start: Double) -> Double {
        (0..<4).reduce(from) { $0 + (to - from) / 4 * spring(start + Double($1) * 0.3) }
    }

    private var brightness: Double { pressed(0.35, 0.85, at: 1) }
    private var volume: Double { pressed(0.2, 0.6, at: 3.3) }

    var body: some View {
        let open = spring(Self.opens) - spring(Self.closes), swap = min(1, max(0, spring(Self.switches)))
        let timer = CGSize(width: set.tools.size.width, height: WhatsNewFilm.mix(230, 190, min(1, max(0, spring(Self.starts + 0.1))))), other = set.first.size
        let size = CGSize(width: timer.width, height: WhatsNewFilm.mix(timer.height, other.height, swap))
        // Close to the notch while that's all there is.
        let near = WhatsNewFilm.mix(1.75, 1.3, min(1, max(0, open))), zoom = WhatsNewFilm.mix(near, 1, swap * min(1, max(0, open)))
        FilmDesktop(bar: max(0, 1 - (zoom - 1) * 6)) {
            ZStack {
                // The loop goes on where it began, once the other is over it.
                set.scene("a", at: 3 + (time > Self.picks + 1 ? time - Self.length : time * 0.28))
                if time > Self.picks { set.scene("b", at: 1 + time - Self.picks).opacity(ramp(Self.picks + 0.25, 0.7) - ramp(Self.closes, 0.6)) }
                // The key does what it says; the loop ends as it began.
                Color.black.opacity(0.6 * (1 - WhatsNewFilm.mix(brightness, 0.35, ramp(Self.closes, 0.6))))
            }
        } notch: {
            ZStack(alignment: .top) {
                level
                charger
                FilmIsland(open: open, size: size) {
                    ZStack(alignment: .top) {
                        ZStack(alignment: .top) {
                            Image(nsImage: set.tools)
                            timers.padding(.horizontal, 16).padding(.top, FilmPlaces.card)
                        }
                        .opacity(1 - min(1, swap * 2))
                        ZStack {
                            Image(nsImage: set.first)
                            Image(nsImage: set.second).opacity(ramp(Self.picks + 0.2, 0.12))
                        }
                        .opacity(max(0, swap * 2 - 1))
                    }
                }
            }
        }
        .scaleEffect(zoom, anchor: .top)
        .clipped()
    }

    private var level: some View {
        let isVolume = time > 3, out = max(0, min(1.04, spring(0.5) - spring(4.8)))
        return FilmDrop(out: out, size: filmLevel) {
            NotchLevelRow(
                reading: .init(kind: isVolume ? .volume : .brightness, level: isVolume ? volume : brightness), layout: FilmDrop<EmptyView>.layout
            )
        }
    }

    private var charger: some View {
        let alert = SystemAlert.sample(.charging), out = max(0, min(1.04, spring(Self.charges) - spring(Self.unplugs)))
        return FilmDrop(out: out, size: SystemAlertRow.size(for: alert, in: FilmDrop<EmptyView>.layout)) {
            SystemAlertRow(alert: alert, layout: FilmDrop<EmptyView>.layout, time: max(0, time - Self.charges))
        }
    }

    /// Turned by hand to 25 and started: the setter goes, and its row counts.
    private var timers: some View {
        let turn = WhatsNewFilm.spring(time, from: Self.turns, response: 1.5, damping: 0.86)
        let minutes = WhatsNewFilm.mix(5, 25, turn), isHeld = time > Self.turns && time < Self.turns + 1.3
        let runs = min(1, max(0, spring(Self.starts + 0.1))), left = 1500 - max(0, floor(time - Self.starts))
        return ToolCard("Timers", symbol: "timer") {
            ZStack(alignment: .trailing) {
                EverydayModePicker(
                    label: "", modes: [(0, "Timer"), (1, "Focus"), (2, "Stopwatch")], selection: .constant(0)
                )
                .opacity(1 - runs)
                EverydayIconButton(symbol: "plus", help: "", size: 20) {}.opacity(runs)
            }
            .frame(height: 20)
        } content: {
            ZStack(alignment: .top) {
                setter(minutes, isHeld: isHeld).opacity(max(0, 1 - runs * 2))
                running(left).opacity(max(0, runs * 2 - 1)).offset(y: 8 * (1 - runs))
            }
            .frame(height: WhatsNewFilm.mix(TimerRuler.height + 8 + EverydayStyle.controlHeight, 34, runs), alignment: .top)
        }
    }

    private func setter(_ minutes: Double, isHeld: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                TimerDial(value: minutes * 60, scale: .minutes, isHeld: isHeld)
                time(minutes.rounded() * 60).frame(width: 100, alignment: .trailing)
                EverydayIconButton(symbol: "play.fill", help: "", size: 34, isProminent: true) {}
                    .scaleEffect(abs(time - Self.starts) < 0.1 ? 0.88 : 1)
            }
            .frame(height: TimerRuler.height)
            HStack(spacing: 6) {
                ForEach([5, 10, 15, 25, 45, 60], id: \.self) { EverydayChip(title: TimerText.short($0 * 60), help: "") {} }
                Spacer(minLength: 8)
                Text("Deep work")
                    .font(.system(size: 11.5)).foregroundStyle(EverydayStyle.paper(0.9))
                    .padding(.horizontal, 10)
                    .frame(width: 132, height: EverydayStyle.controlHeight, alignment: .leading)
                    .background(Capsule().fill(EverydayStyle.paper(0.04)))
                    .overlay(Capsule().strokeBorder(EverydayStyle.paper(0.08), lineWidth: 0.5))
            }
            .frame(height: EverydayStyle.controlHeight)
        }
    }

    private func running(_ left: Double) -> some View {
        HStack(spacing: 10) {
            EverydayIconButton(symbol: "pause.fill", help: "", size: 28) {}
            VStack(alignment: .leading, spacing: 1) {
                Text("Deep work").font(.system(size: 12, weight: .semibold)).foregroundStyle(EverydayStyle.paper(0.92))
                Text("Ends at 10:06 AM").font(.system(size: 11)).foregroundStyle(EverydayStyle.paper(0.5))
            }
            Spacer(minLength: 8)
            TimerDial(value: left, scale: .counting(down: 1500), isCompact: true).frame(width: 168)
            time(left)
            EverydayChip(title: "+1m", help: "") {}
            EverydayIconButton(symbol: "xmark", help: "", size: 26) {}
        }
        .frame(height: 34)
    }

    private func time(_ seconds: Double) -> some View {
        Text(TimerText.countdown(seconds))
            .font(.system(size: 24, weight: .light)).monospacedDigit().foregroundStyle(EverydayStyle.paper(0.95))
    }
}

private extension FilmPlaces {
    /// How far down Tools' first card starts.
    static let card: CGFloat = 88
}
