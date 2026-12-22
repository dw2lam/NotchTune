import Foundation

/// How a wheel of cards rolls: it follows the finger, glides on when let go
/// and always comes to rest on a card. Positions are in cards: 2.5 is halfway
/// between the third and the fourth.
///
/// A glide is a spring that never overshoots, tuned to start at the speed the
/// finger left it with, so letting go doesn't change how fast it's going.
struct WheelMotion: Equatable, Sendable {
    private(set) var position: Double = 0
    /// Cards per second.
    private(set) var velocity: Double = 0
    /// The card it's on its way to; nil while held or at rest.
    private(set) var target: Int?
    private var stiffness: Double = Self.settle
    private(set) var count: Int

    /// Spring rates (1/s): coming to rest on the nearest card, and rolling to
    /// one that was asked for.
    private static let settle = 15.0
    private static let spin = 9.0
    /// The least while closing in on it.
    private static let arrive = 11.0
    /// How far a flick carries: this many seconds at the speed it had.
    private static let glide = 0.32
    /// The most it can be pulled past either end.
    private static let slack = 0.45

    init(count: Int, position: Int = 0) {
        self.count = max(0, count)
        self.position = Double(min(max(position, 0), max(0, count - 1)))
    }

    var last: Int { max(0, count - 1) }
    /// The card in the middle.
    var centered: Int { clamp(Int(position.rounded())) }
    var isMoving: Bool { target != nil }

    private func clamp(_ index: Int) -> Int { min(max(index, 0), last) }

    /// A finger came down on it.
    mutating func hold() {
        target = nil
        velocity = 0
    }

    /// Follows the finger. Past either end it gives less the further it's
    /// pulled.
    mutating func drag(by cards: Double) {
        hold()
        let end = Double(last)
        let isPulledOut = (position <= 0 && cards < 0) || (position >= end && cards > 0)
        guard isPulledOut else {
            position = min(max(position + cards, -Self.slack), end + Self.slack)
            return
        }
        let over = position < 0 ? -position : max(0, position - end)
        let moved = cards * 0.5 * (1 - over / Self.slack)
        position = min(max(position + moved, -Self.slack), end + Self.slack)
    }

    /// Let go at `speed` cards per second: glides on and stops on a card. A
    /// flick always gets somewhere, however short.
    mutating func release(at speed: Double) {
        var landing = clamp(Int((position + speed * Self.glide).rounded()))
        if abs(speed) > 1.5, landing == centered {
            landing = clamp(Int(speed > 0 ? position.rounded(.up) : position.rounded(.down)))
        }
        let distance = Double(landing) - position
        let keepsGoing = distance * speed > 0
        velocity = keepsGoing ? speed : 0
        stiffness = keepsGoing ? min(max(abs(speed / distance), 4), Self.settle) : Self.settle
        target = landing
    }

    /// Rolls to a card, from wherever it is and however fast it's going.
    mutating func spin(to index: Int) {
        stiffness = abs(Double(clamp(index)) - position) < 1.5 ? Self.settle : Self.spin
        target = clamp(index)
    }

    /// Straight there.
    mutating func jump(to index: Int) {
        hold()
        position = Double(clamp(index))
    }

    /// The same card stays in the middle while the ones around it change.
    mutating func reload(count: Int, centered: Int) {
        self.count = max(0, count)
        jump(to: centered)
    }

    /// `seconds` later. A critically damped spring, solved rather than
    /// stepped, so a slow frame can't throw it off.
    mutating func advance(by seconds: Double) {
        guard let target else { return }
        let time = min(max(seconds, 0), 0.1)
        let offset = position - Double(target)
        // A long glide is a soft spring; its last card shouldn't drag on.
        if abs(offset) < 0.75 { stiffness = max(stiffness, Self.arrive) }
        let pull = velocity + stiffness * offset
        let decay = exp(-stiffness * time)
        let remaining = (offset + pull * time) * decay
        velocity = (velocity - stiffness * pull * time) * decay
        position = Double(target) + remaining
        if abs(remaining) < 0.002, abs(velocity) < 0.05 {
            position = Double(target)
            velocity = 0
            self.target = nil
        }
    }
}

/// Turns a stream of scroll events into one gesture: which way it goes and
/// how fast it was going at the end.
struct WheelSwipe: Equatable, Sendable {
    enum Axis: Sendable { case horizontal, vertical }

    private(set) var axis: Axis?
    /// Recent travel: points and when.
    private var samples: [(points: Double, time: TimeInterval)] = []

    static func == (a: Self, b: Self) -> Bool {
        a.axis == b.axis && a.samples.map(\.points) == b.samples.map(\.points)
    }

    /// The travel along the way the swipe started, forwards positive: content
    /// pushed left or up brings the next card.
    mutating func move(x: Double, y: Double, at time: TimeInterval) -> Double {
        if axis == nil, x != 0 || y != 0 {
            axis = abs(x) >= abs(y) ? .horizontal : .vertical
        }
        let points = axis == .vertical ? -y : -x
        samples.append((points, time))
        samples.removeAll { time - $0.time > 0.1 }
        return points
    }

    /// Points per second when the fingers left. Resting first is no flick.
    func speed(at time: TimeInterval) -> Double {
        guard let first = samples.first, let last = samples.last, time - last.time < 0.06 else { return 0 }
        let span = max(last.time - first.time, 1.0 / 120)
        return samples.dropFirst().reduce(0) { $0 + $1.points } / span
    }
}
