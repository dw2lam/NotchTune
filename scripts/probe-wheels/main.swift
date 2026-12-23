// The notch editor's real wheels, clicked and dragged: as in an app
// ("app"), or without one running, like the tests ("bare").
import AppKit
import SwiftUI

enum NotchHaptics { enum Kind { case buttons }; static func play(_ kind: Kind) {} }

@MainActor final class Seen { var picks = 0; var choice = 0 }

struct Library: View {
    let wheel: WheelModel, seen: Seen
    var body: some View {
        DrumWheel(wheel: wheel, ids: Array(0..<20), cardSize: CGSize(width: 172, height: 118), onPick: { _ in seen.picks += 1 }) { id in
            Text("\(id)").frame(width: 172, height: 118).background(.gray)
        }
        .frame(width: 620, height: 264).background { WheelInput(wheel: wheel) }
    }
}
struct Dial: View {
    let seen: Seen
    @State private var choice = 0
    var body: some View {
        RollDial("Show", options: [(0, "A"), (1, "B")], selection: Binding(get: { choice }, set: { choice = $0; seen.choice = $0 }))
            .frame(width: 620, height: 264)
    }
}

let mode = CommandLine.arguments.dropFirst().first ?? "app"
let places = CommandLine.arguments.dropFirst(2).compactMap { Double($0) }

@MainActor func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@MainActor func settle(_ seconds: Double) async {
    try? await Task.sleep(for: .seconds(seconds))
    for _ in 0..<4 { pump(0.02); try? await Task.sleep(for: .milliseconds(1)) }
}

@MainActor func run() async {
    print("\(mode): macOS \(ProcessInfo.processInfo.operatingSystemVersionString), reduce motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), policy \(NSApplication.shared.activationPolicy().rawValue), running \(NSApplication.shared.isRunning)")
    for x in places {
        for name in ["library", "dial"] {
            let seen = Seen(), wheel = WheelModel(count: 20, centered: 5, spacing: 150, loops: true)
            let view = name == "library" ? AnyView(Library(wheel: wheel, seen: seen)) : AnyView(Dial(seen: seen))
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: 620, height: 264)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: x, y: 0), size: host.frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            await settle(0.5)
            func send(_ type: NSEvent.EventType, _ x: CGFloat) {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 132), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
            }
            func state() -> String { name == "library" ? "card \(wheel.centered) picks \(seen.picks) moving \(wheel.isMoving)" : "choice \(seen.choice)" }
            var log = ["start \(state())"]
            for (what, at) in [("middle", 310.0), ("right", name == "library" ? 480 : 385)] {
                send(.leftMouseDown, at); pump(0.05); send(.leftMouseUp, at)
                await settle(1.2)
                log.append("\(what) \(state())")
            }
            var at = 400.0
            send(.leftMouseDown, at)
            for _ in 0..<(name == "library" ? 18 : 9) { at -= 9; send(.leftMouseDragged, at); pump(0.012) }
            await settle(0.15)
            send(.leftMouseUp, at)
            await settle(1.2)
            log.append("drag \(state())")
            print("  x \(Int(x)) \(name): " + log.joined(separator: " | "))
            window.orderOut(nil)
        }
    }
    fflush(stdout)
    exit(0)
}

setvbuf(stdout, nil, _IOLBF, 0)
Task { @MainActor in await run() }
if mode == "app" {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
} else {
    while true { RunLoop.main.run(until: Date().addingTimeInterval(1)) }
}
