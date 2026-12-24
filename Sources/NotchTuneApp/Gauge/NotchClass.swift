import CoreGraphics
import Foundation
import NotchTuneCore

/// How much the notch makes of something that comes out by itself, from the
/// least to the most. How large it gets, how long it stays and what it waits
/// for follow from its class, so a new thing only has to say which it is.
enum NotchClass: Int, CaseIterable, Comparable, Sendable {
    /// The answer to what a hand just did: a level, the charger. Its sign and
    /// its figure go beside the cutout and its meter below. Seen at once or
    /// not at all.
    case glance
    /// Something to know, in a line of words: a warning, or a finish that has
    /// already had its card.
    case notice
    /// Worth reading, and worth the room: what an agent did.
    case result
    /// An agent can't go on without an answer.
    case request

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// The notch opens into a card for it. The others only hang from it.
    var isCard: Bool { self >= .result }

    /// How far below the notch it may reach. A card's room is a share of the
    /// screen (`screenShare`).
    var reach: CGFloat { self == .glance ? 48 : 50 }

    /// The most of the screen's height a card may take, the notch included.
    var screenShare: CGFloat {
        switch self {
        case .glance, .notice: 0
        case .result: 0.2
        case .request: 0.42
        }
    }

    /// Seconds before it tucks back by itself; nil until it's answered.
    var stays: TimeInterval? {
        switch self {
        case .glance: 1.4
        case .notice, .result: 6
        case .request: nil
        }
    }

    var canWait: Bool { self != .glance }

    /// Whether it comes out while `card` is open. A glance does, small under
    /// it; anything else waits until what's more important has gone.
    func comesOut(beside card: NotchClass?) -> Bool {
        guard let card else { return true }
        return self == .glance || self > card
    }

    /// The card an agent's session gets.
    init(card phase: SessionPhase?) {
        switch phase {
        case .completed, .running, nil: self = .result
        case .waitingForApproval, .waitingForAnswer: self = .request
        }
    }
}

extension SystemAlert.Kind {
    var notchClass: NotchClass { self == .charging ? .glance : .notice }
}
