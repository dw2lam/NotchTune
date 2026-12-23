import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The selected tab's pill between two tabs: up, across, down.
@MainActor
struct IslandTabGlideTests {
    private typealias Span = IslandTabGlide.Span
    private let here = Span(minX: 0, maxX: 60)
    private let there = Span(minX: 200, maxX: 280)

    private func times(_ from: TimeInterval, _ to: TimeInterval) -> [TimeInterval] {
        Array(stride(from: from, through: to, by: 1.0 / 120))
    }

    @Test
    func itLiftsGlidesAndIsLaidDown() {
        let held = IslandTabGlide(liftingFrom: here, at: 0)
        #expect(held.lift(at: 0) == 0 && held.span(at: 0) == here)
        #expect(held.lift(at: 0.3) > 0.95 && held.span(at: 0.3) == here && held.end == .infinity, "it stays up while the button is down")

        let glide = held.landing(on: there, at: 0.08)
        #expect(glide.span(at: 0.08) == here && abs(glide.lift(at: 0.08) - held.lift(at: 0.08)) < 0.001)
        let track = times(0.08, glide.end)
        #expect((track.map(glide.lift(at:)).max() ?? 0) > 0.9)
        // The front edge is ahead, so it's longer on the way than either tab.
        #expect((track.map { glide.span(at: $0).width }.max() ?? 0) > 100)
        #expect(track.allSatisfy { glide.span(at: $0).width > 40 })
        #expect(glide.span(at: glide.end) == there && glide.lift(at: glide.end) == 0)
        #expect(glide.duration < 0.8)
    }

    @Test
    func nothingJumps() {
        for (from, to) in [(here, there), (there, here), (here, here), (Span(minX: 64, maxX: 120), here)] {
            let glide = IslandTabGlide(liftingFrom: from, at: 0).landing(on: to, at: 0.05)
            let track = times(0.05, glide.end + 0.05)
            for (a, b) in zip(track, track.dropFirst()) {
                #expect(abs(glide.lift(at: b) - glide.lift(at: a)) < 0.14)
                #expect(abs(glide.span(at: b).minX - glide.span(at: a).minX) < 26)
                #expect(abs(glide.span(at: b).maxX - glide.span(at: a).maxX) < 26)
            }
            // It's as good as there when the flat pill takes over.
            let last = glide.end - 0.001
            #expect(abs(glide.span(at: last).minX - to.minX) < 0.75 && abs(glide.span(at: last).maxX - to.maxX) < 0.75)
            #expect(abs(glide.lift(at: last)) < 0.03)
        }
    }

    /// Another click on the way: it goes on from where it is, as fast as it was.
    @Test
    func itTurnsAroundMidway() {
        let first = IslandTabGlide(liftingFrom: here, at: 0).landing(on: there, at: 0)
        let turn = 0.18
        let second = first.landing(on: here, at: turn)
        #expect(second.span(at: turn) == first.span(at: turn) && second.lift(at: turn) == first.lift(at: turn))
        let step = 1.0 / 240
        let before = first.span(at: turn).maxX - first.span(at: turn - step).maxX
        let after = second.span(at: turn + step).maxX - second.span(at: turn).maxX
        #expect(before > 0 && after > 0 && abs(after - before) < 2, "\(before) then \(after)")
        #expect(second.span(at: second.end) == here)
    }

    /// In hand it's under the pointer at once, and closes what was left of the
    /// way to it on top of that.
    @Test
    func inHandItGoesAlongWithThePointer() {
        let lifted = IslandTabGlide(liftingFrom: here, at: 0)
        let along = Span(minX: 33, maxX: 95)
        #expect(lifted.held(over: here, at: 0).carried(to: along).span(at: 0) == along)
        #expect(lifted.held(over: here, at: 0).carried(to: along).end == .infinity)

        let coming = lifted.held(over: there, at: 0)
        let carried = coming.carried(to: Span(minX: 210, maxX: 290))
        #expect(abs(carried.span(at: 0.1).minX - coming.span(at: 0.1).minX - 10) < 0.001)
        #expect(abs(carried.span(at: 1.5).minX - 210) < 0.1 && carried.lift(at: 1.5) > 0.99)

        let down = carried.landing(on: here, at: 1.5)
        #expect(down.span(at: 1.5) == carried.span(at: 1.5) && down.span(at: down.end) == here && down.lift(at: down.end) == 0)
        #expect(down.carried(to: there) == down, "not in hand any more")
    }

    @Test
    func betweenTwoTabsItsAsWideAsBoth() throws {
        let tabs = [Span(minX: 0, maxX: 60), Span(minX: 64, maxX: 144), Span(minX: 148, maxX: 188)]
        for tab in tabs { #expect(IslandTabGlide.span(at: tab.midX, among: tabs) == tab) }
        let between = try #require(IslandTabGlide.span(at: 67, among: tabs))
        #expect(between.midX == 67 && between.width == 70)
        #expect(IslandTabGlide.span(at: -50, among: tabs) == tabs[0] && IslandTabGlide.span(at: 900, among: tabs) == tabs[2])
        #expect([-50, 61, 63, 145, 147, 900].map { IslandTabGlide.index(at: $0, among: tabs) } == [0, 0, 1, 1, 2, 2])
        #expect(IslandTabGlide.span(at: 5, among: []) == nil && IslandTabGlide.index(at: 5, among: []) == nil)
    }

    /// A jiggling tab's frame wavers; that mustn't send it off again.
    @Test
    func onlyARealMoveIsFollowed() {
        let glide = IslandTabGlide(liftingFrom: here, at: 0).landing(on: there, at: 0)
        #expect(!glide.isFar(from: there) && !glide.isFar(from: Span(minX: 199.2, maxX: 280.9)))
        #expect(glide.isFar(from: Span(minX: 180, maxX: 262)))
    }

    @Test
    func itStaysOnTheBar() {
        let glide = IslandTabGlide(liftingFrom: here, at: 0).landing(on: there, at: 0.05)
        for time in times(0, glide.end) {
            let frame = glide.frame(at: time, barHeight: 30, pillHeight: 30)
            // The bar has 8pt under it and 10 over it.
            #expect(frame.minY >= -5 && frame.maxY <= 35)
            #expect(frame.height > 24)
        }
    }

    /// Set `NOTCHTUNE_TABBAR_RENDER_DIR` for a strip of the way across.
    @Test
    func theWayAcrossRenders() throws {
        let names = ["Agents", "Music", "Shelf", "System", "Audio"]
        func span(_ index: Int) -> Span { Span(minX: CGFloat(index) * 84, maxX: CGFloat(index) * 84 + 80) }
        let glide = IslandTabGlide(liftingFrom: span(1), at: 0).landing(on: span(3), at: 0.06)
        let strip = VStack(spacing: 14) {
            ForEach([0, 0.06, 0.12, 0.18, 0.24, 0.32, 0.42, 0.55, 0.8], id: \.self) { now in
                HStack(spacing: 4) {
                    ForEach(names, id: \.self) { name in
                        Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(name == "System" ? 1 : 0.5))
                            .frame(width: 80, height: 30)
                    }
                }
                .background { IslandTabGlideFloor(glide: now < 0.06 ? IslandTabGlide(liftingFrom: span(1), at: 0) : glide, now: now, pillHeight: 30, usesGlass: false) }
                .overlay { IslandTabLens(glide: now < 0.06 ? IslandTabGlide(liftingFrom: span(1), at: 0) : glide, now: now, pillHeight: 30, usesGlass: false) }
            }
        }
        .padding(16)
        .background(Color(red: 0.035, green: 0.035, blue: 0.04))
        let renderer = ImageRenderer(content: strip)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        #expect(image.size.width > 400)
        if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_TABBAR_RENDER_DIR"],
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("tab-glide.png"))
        }
    }
}
