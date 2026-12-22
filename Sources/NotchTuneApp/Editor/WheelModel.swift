import AppKit
import Observation
import SwiftUI

/// A wheel on screen: its motion, the card in the middle and a tick for each
/// one that passes. It can go round and round, so there's always a card on
/// either side. Draws frames only while it's rolling.
@MainActor
@Observable
final class WheelModel {
    /// Where it's drawn, in places: going round, every card has many.
    private(set) var position: Double
    /// The card in the middle. Changes once per card, so only what follows
    /// the card redraws with it.
    private(set) var centered: Int
    private(set) var count: Int
    /// Points of travel per card.
    @ObservationIgnored let spacing: CGFloat
    @ObservationIgnored let loops: Bool
    /// Jumps instead of rolling (Reduce Motion).
    @ObservationIgnored var skipsMotion = false
    /// A new card reached the middle.
    @ObservationIgnored var onChange: ((Int) -> Void)?
    /// Starts the display link; set by the view that has one.
    @ObservationIgnored var needsFrames: (() -> Void)?
    @ObservationIgnored private var motion: WheelMotion
    @ObservationIgnored private var place: Int
    @ObservationIgnored private var lastTick: TimeInterval = 0

    /// Ticks closer together than this run into one buzz.
    private static let tickInterval: TimeInterval = 0.03
    /// Times round before it would run into an end: nobody gets there.
    private static let laps = 1000

    init(count: Int, centered: Int = 0, spacing: CGFloat, loops: Bool = false) {
        self.count = count
        self.spacing = spacing
        self.loops = loops
        motion = Self.motion(count: count, centered: centered, loops: loops)
        position = motion.position
        place = motion.centered
        self.centered = count > 0 ? place % count : 0
    }

    private static func motion(count: Int, centered: Int, loops: Bool) -> WheelMotion {
        loops
            ? WheelMotion(count: count * laps, position: count * (laps / 2) + centered)
            : WheelMotion(count: count, position: centered)
    }

    var isMoving: Bool { motion.isMoving }

    /// The card at a place, or nil past an end.
    func card(at place: Int) -> Int? {
        guard count > 0, place >= 0, place < motion.count else { return nil }
        return place % count
    }

    func hold() { motion.hold() }

    func drag(by points: Double) {
        motion.drag(by: points / spacing)
        publish()
    }

    func release(at pointsPerSecond: Double) {
        motion.release(at: pointsPerSecond / spacing)
        move()
    }

    /// Rolls to a card, the short way round.
    func spin(to card: Int) {
        guard count > 0 else { return }
        var way = card - centered
        if loops {
            if way > count / 2 { way -= count } else if way < -(count / 2) { way += count }
        }
        spin(toPlace: place + way)
    }

    func spin(toPlace place: Int) {
        motion.spin(to: place)
        move()
    }

    /// One card on from where it's going, so quick presses add up.
    func step(by cards: Int) {
        spin(toPlace: (motion.target ?? place) + cards)
    }

    /// New cards around the one in the middle, which is `centered` now.
    func reload(count: Int, centered: Int) {
        self.count = count
        motion = Self.motion(count: count, centered: centered, loops: loops)
        publish(ticks: false)
    }

    /// One frame. False once it's at rest.
    func advance(by seconds: TimeInterval) -> Bool {
        motion.advance(by: seconds)
        publish()
        return motion.isMoving
    }

    private func move() {
        if skipsMotion {
            motion.jump(to: motion.target ?? place)
            publish()
        } else if motion.isMoving {
            needsFrames?()
        }
    }

    private func publish(ticks: Bool = true) {
        if position != motion.position { position = motion.position }
        place = motion.centered
        let card = count > 0 ? place % count : 0
        guard centered != card else { return }
        centered = card
        guard ticks else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastTick >= Self.tickInterval {
            lastTick = now
            NotchHaptics.play(.buttons)
        }
        onChange?(card)
    }
}
