// Which clicks and drags reach a view, by what's put on it.
import AppKit
import SwiftUI

@MainActor final class Seen { var taps: [Int] = []; var drags = 0 }

final class SilentView: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
struct Silent: NSViewRepresentable {
    func makeNSView(context: Context) -> SilentView { SilentView() }
    func updateNSView(_ view: SilentView, context: Context) {}
}

struct Cards: View {
    let seen: Seen
    var body: some View {
        ZStack {
            ForEach(-1...1, id: \.self) { place in
                Text("\(place)").frame(width: 76, height: 30).contentShape(Rectangle())
                    .offset(x: Double(place) * 84).onTapGesture { seen.taps.append(place) }
            }
        }
        .frame(width: 244, height: 30).contentShape(Capsule())
    }
}
struct Drag: ViewModifier {
    let seen: Seen
    func body(content: Content) -> some View { content.gesture(DragGesture(minimumDistance: 3).onChanged { _ in seen.drags += 1 }) }
}
var fade: LinearGradient { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing) }

@MainActor func cases(_ s: @escaping () -> Seen) -> [(String, (Seen) -> AnyView)] { [
    ("taps", { AnyView(Cards(seen: $0)) }),
    ("taps, drag", { AnyView(Cards(seen: $0).modifier(Drag(seen: $0))) }),
    ("taps, drag, mask", { AnyView(Cards(seen: $0).modifier(Drag(seen: $0)).mask { fade }) }),
    ("taps, drag, view behind", { AnyView(Cards(seen: $0).modifier(Drag(seen: $0)).background { Silent() }) }),
    ("taps, drag, mask, view behind (the app)", { AnyView(Cards(seen: $0).modifier(Drag(seen: $0)).mask { fade }.background { Silent() }) }),
    ("mask that takes no clicks", { AnyView(Cards(seen: $0).modifier(Drag(seen: $0)).mask { fade.allowsHitTesting(false) }) }),
    ("mask inside, drag outside", { AnyView(Cards(seen: $0).mask { fade }.contentShape(Capsule()).modifier(Drag(seen: $0))) }),
    ("view behind that takes no clicks", { AnyView(Cards(seen: $0).modifier(Drag(seen: $0)).background { Silent().allowsHitTesting(false) }) }),
    ("view in front", { AnyView(Cards(seen: $0).modifier(Drag(seen: $0)).overlay { Silent() }) }),
] }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

@MainActor func run() async {
    func settle(_ s: Double) async {
        try? await Task.sleep(for: .seconds(s))
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)); try? await Task.sleep(for: .milliseconds(1)) }
    }
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), screens \(NSScreen.screens.map(\.frame))")
    for (origin, where_) in [(CGPoint(x: -20_000, y: 0), "off screen"), (CGPoint(x: 100, y: 100), "on screen")] {
        for (name, make) in cases({ Seen() }) {
            let seen = Seen(), host = NSHostingView(rootView: make(seen).frame(width: 300, height: 80))
            host.frame = CGRect(x: 0, y: 0, width: 300, height: 80)
            let window = NSWindow(contentRect: CGRect(origin: origin, size: host.frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            await settle(0.4)
            func send(_ type: NSEvent.EventType, _ x: CGFloat) {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 40), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
            }
            for x in [150.0, 234.0] {
                send(.leftMouseDown, x); RunLoop.main.run(until: Date().addingTimeInterval(0.05)); send(.leftMouseUp, x)
                await settle(0.3)
            }
            var x = 200.0
            send(.leftMouseDown, x)
            for _ in 0..<10 { x -= 9; send(.leftMouseDragged, x); RunLoop.main.run(until: Date().addingTimeInterval(0.012)) }
            send(.leftMouseUp, x)
            await settle(0.2)
            print("\(where_) | \(name) | taps \(seen.taps) \(seen.taps == [0, 1] ? "ok" : "WRONG") | drags \(seen.drags > 0 ? "ok" : "NONE") | hit \(host.hitTest(CGPoint(x: 150, y: 40)).map { String(describing: type(of: $0)).prefix(24) } ?? "nil")")
            window.orderOut(nil)
        }
    }
    exit(0)
}
Task { @MainActor in await run() }
app.run()
