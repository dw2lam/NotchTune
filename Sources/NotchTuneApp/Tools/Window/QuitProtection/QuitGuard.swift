// Ported from Vorssaint (Core/QuitProtectionSupport.swift, Services/QuitProtection/QuitProtectionService.swift),
// GPL-3.0-or-later. Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

enum QuitGuardKey: String, CaseIterable, Sendable {
    case quit, close

    var letter: String { self == .quit ? "q" : "w" }
    var label: String { self == .quit ? "⌘Q" : "⌘W" }

    /// Goes by the character the layout types with ⌘, so Dvorak and AZERTY
    /// work; layouts that type no Latin letter go by the key's place.
    init?(keyCode: Int64, characters: String) {
        let typed = characters.lowercased()
        if let match = Self.allCases.first(where: { $0.letter == typed }) {
            self = match
        } else if typed.unicodeScalars.first?.isASCII != true || typed.isEmpty {
            switch Int(keyCode) {
            case kVK_ANSI_Q: self = .quit
            case kVK_ANSI_W: self = .close
            default: return nil
            }
        } else {
            return nil
        }
    }
}

enum QuitGuardMethod: String, CaseIterable, Sendable {
    case hold, doublePress, extraModifier
}

/// Only the two that leave ⌘Q's neighbors alone: ⌃⌘Q locks the screen.
enum QuitGuardModifier: String, CaseIterable, Sendable {
    case shift, option

    var flag: CGEventFlags { self == .shift ? .maskShift : .maskAlternate }
    var symbol: String { self == .shift ? "⇧" : "⌥" }
}

enum QuitGuardScope: String, CaseIterable, Sendable {
    case all, only, except
}

struct QuitGuardRule: Equatable, Sendable {
    var isOn: Bool
    var method = QuitGuardMethod.hold
    var holdTime = 800.0
    var pressTime = 600.0
    var modifier = QuitGuardModifier.shift
}

struct QuitProtectionOptions: WindowOptionSet {
    static let holdTimes = 250.0...2000.0
    static let pressTimes = 200.0...1500.0

    var quit = QuitGuardRule(isOn: true)
    var close = QuitGuardRule(isOn: false)
    var scope = QuitGuardScope.all
    var apps: [String] = []
    var showsPrompt = true

    init() {}

    init(from store: OptionStore) {
        quit = Self.rule("quit", isOn: true, store)
        close = Self.rule("close", isOn: false, store)
        scope = store.choice("scope", .all)
        apps = store.apps("apps")
        showsPrompt = store.bool("showsPrompt", true)
    }

    private static func rule(_ name: String, isOn: Bool, _ store: OptionStore) -> QuitGuardRule {
        QuitGuardRule(
            isOn: store.bool("\(name).on", isOn), method: store.choice("\(name).method", .hold),
            holdTime: store.number("\(name).holdTime", 800, in: holdTimes),
            pressTime: store.number("\(name).pressTime", 600, in: pressTimes),
            modifier: store.choice("\(name).modifier", .shift)
        )
    }

    func save(to store: OptionStore) {
        for (name, rule) in [("quit", quit), ("close", close)] {
            store.set("\(name).on", rule.isOn)
            store.set("\(name).method", rule.method.rawValue)
            store.set("\(name).holdTime", rule.holdTime)
            store.set("\(name).pressTime", rule.pressTime)
            store.set("\(name).modifier", rule.modifier.rawValue)
        }
        store.set("scope", scope.rawValue)
        store.set("apps", apps)
        store.set("showsPrompt", showsPrompt)
    }

    func protects(_ bundleID: String?) -> Bool {
        let isListed = bundleID.map(apps.contains) ?? false
        return switch scope {
        case .all: true
        case .only: isListed
        case .except: !isListed
        }
    }

    func rule(for key: QuitGuardKey) -> QuitGuardRule { key == .quit ? quit : close }
}

/// Decides what happens to each key while ⌘Q and ⌘W are guarded. Runs on
/// the event tap's thread; time comes in with each event.
struct QuitGuardMachine: Sendable {
    enum Input: Sendable {
        case down(key: QuitGuardKey?, keyCode: Int64, flags: CGEventFlags, isRepeat: Bool)
        case up(keyCode: Int64)
        case flags(CGEventFlags)
        /// The hold timer went off; `ticket` names the hold it was for.
        case holdElapsed(ticket: Int)
    }

    enum Effect: Equatable, Sendable {
        case none
        /// Show the prompt; for a hold, come back with `ticket` at its end.
        case ask(QuitGuardKey, QuitGuardRule, ticket: Int)
        case hide
        /// Let the app have the key.
        case send(QuitGuardKey)
    }

    private enum State: Sendable {
        case idle
        case holding(QuitGuardKey, keyCode: Int64, ticket: Int)
        case waiting(QuitGuardKey, until: TimeInterval)
    }

    private static let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
    private var state = State.idle
    /// A guarded key that's still down: its repeats must not reach the app,
    /// or holding ⌘Q would go on to quit whatever comes forward next.
    private var heldKey: Int64?
    private var ticket = 0

    mutating func handle(
        _ input: Input, at now: TimeInterval, rule: (QuitGuardKey) -> QuitGuardRule?
    ) -> (swallow: Bool, effect: Effect) {
        switch input {
        case .up(let keyCode):
            guard heldKey == keyCode else { return (false, .none) }
            heldKey = nil
            if case .holding = state {
                state = .idle
                return (true, .hide)
            }
            return (true, .none)

        case .flags(let flags):
            guard case .holding = state, !flags.contains(.maskCommand) else { return (false, .none) }
            state = .idle
            return (false, .hide)

        case .holdElapsed(let elapsed):
            guard case .holding(let key, _, let ticket) = state, ticket == elapsed else { return (false, .none) }
            state = .idle
            return (false, .send(key))

        case .down(let key, let keyCode, let flags, let isRepeat):
            if isRepeat { return (heldKey == keyCode, .none) }
            // A second press that never came: Esc and the rest are ordinary again.
            if case .waiting(_, let until) = state, now > until { state = .idle }
            if keyCode == Int64(kVK_Escape), isAsking {
                state = .idle
                return (true, .hide)
            }
            let held = flags.intersection(Self.modifiers)
            guard let key, held.contains(.maskCommand), let rule = rule(key), rule.isOn else {
                // Typing on is a change of mind.
                guard isAsking else { return (false, .none) }
                state = .idle
                return (false, .hide)
            }
            if rule.method == .extraModifier, held == [.maskCommand, rule.modifier.flag] {
                heldKey = keyCode
                state = .idle
                return (true, .send(key))
            }
            // ⇧⌘Q, ⌥⌘W and the rest are other commands.
            guard held == .maskCommand else { return (false, .none) }
            heldKey = keyCode
            if case .waiting(key, let until) = state, now <= until {
                state = .idle
                return (true, .send(key))
            }
            ticket += 1
            switch rule.method {
            case .hold: state = .holding(key, keyCode: keyCode, ticket: ticket)
            case .doublePress: state = .waiting(key, until: now + rule.pressTime / 1000)
            case .extraModifier: state = .idle
            }
            return (true, .ask(key, rule, ticket: ticket))
        }
    }

    private var isAsking: Bool {
        if case .idle = state { return false }
        return true
    }
}
