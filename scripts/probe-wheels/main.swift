// The notch editor's real wheels, clicked in several places and with the
// search field in several states; what gets each click; and other ways of
// taking clicks. Arguments: app|bare, which share of the cases, of how many.
import AppKit
import SwiftUI

enum NotchHaptics { enum Kind { case buttons }; static func play(_ kind: Kind) {} }

@MainActor final class Seen {
    var log: [String] = []
    func note(_ what: String) { log.append(what) }
    func take() -> String { defer { log = [] }; return log.isEmpty ? "NOTHING" : log.joined(separator: ",") }
}

// MARK: The dial

struct RealDial: View {
    let seen: Seen
    @State private var choice = 0
    var body: some View {
        RollDial("Show", options: [(0, "Amount"), (1, "Percent")], selection: Binding(get: { choice }, set: { choice = $0; seen.note("set \($0)") }))
            .frame(width: 620, height: 264)
    }
}

// MARK: The library

enum Field: String, CaseIterable { case none, idle, focused, left, native }
enum Taps: String, CaseIterable { case wheel, tap, button, press, both, appkit }

final class Catcher: NSView {
    var seen: Seen?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { seen?.note("down") }
    override func mouseDragged(with event: NSEvent) { seen?.note("drag") }
    override func mouseUp(with event: NSEvent) { seen?.note("up") }
}
struct Catch: NSViewRepresentable {
    let seen: Seen
    func makeNSView(context: Context) -> Catcher { let view = Catcher(); view.seen = seen; return view }
    func updateNSView(_ view: Catcher, context: Context) {}
}
struct NativeField: NSViewRepresentable {
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: "")
        field.isBordered = false
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }
    func updateNSView(_ view: NSTextField, context: Context) {}
}

struct Page: View {
    let wheel: WheelModel, seen: Seen, field: Field, taps: Taps
    @State private var text = ""
    @FocusState private var isSearching: Bool

    var body: some View {
        VStack(spacing: 10) {
            top.frame(height: 30)
            target.frame(height: 118)
        }
        .padding(.top, 2)
        .frame(width: 620, height: 264, alignment: .top)
        .background { WheelInput(wheel: wheel) }
        .onAppear { isSearching = field == .focused || field == .left }
    }

    @ViewBuilder private var top: some View {
        switch field {
        case .none: Color.clear
        case .native: NativeField().frame(width: 300, height: 20)
        case .idle, .focused, .left: TextField("Search", text: $text).textFieldStyle(.plain).focused($isSearching)
        }
    }

    @ViewBuilder private var target: some View {
        switch taps {
        case .wheel:
            DrumWheel(wheel: wheel, ids: Array(0..<20), cardSize: CGSize(width: 172, height: 118), onPick: { _ in seen.note("pick") }) { id in
                Text("\(id)").frame(width: 172, height: 118).background(.gray)
            }
        case .tap: Color.gray.contentShape(Rectangle()).onTapGesture { seen.note("tap") }
        case .button: Button { seen.note("button") } label: { Color.gray.contentShape(Rectangle()) }.buttonStyle(.plain)
        case .press: Color.gray.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { _ in seen.note("press") }.onEnded { _ in seen.note("end") })
        case .both: Color.gray.contentShape(Rectangle()).onTapGesture { seen.note("tap") }.gesture(DragGesture(minimumDistance: 3).onChanged { _ in seen.note("drag") })
        case .appkit: Color.gray.overlay { Catch(seen: seen) }
        }
    }
}

// MARK: Windows

final class KeyWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}
final class Host: NSHostingView<AnyView> {
    var seen: Seen?
    var hits: [String] = []
    override func hitTest(_ point: NSPoint) -> NSView? {
        let view = super.hitTest(point)
        hits.append(view === self ? "host" : view.map { String(describing: type(of: $0)) } ?? "nil")
        return view
    }
    override func mouseDown(with event: NSEvent) { hits.append("mouseDown"); super.mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) { hits.append("mouseUp"); super.mouseUp(with: event) }
    func take() -> String { defer { hits = [] }; return hits.isEmpty ? "-" : hits.joined(separator: ">") }
}

@MainActor func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@MainActor func settle(_ seconds: Double) async {
    try? await Task.sleep(for: .seconds(seconds))
    for _ in 0..<4 { pump(0.02); try? await Task.sleep(for: .milliseconds(1)) }
}

/// Clicks at each point (from the top left), then drags from the last.
@MainActor func check(_ name: String, _ seen: Seen, wheel: WheelModel? = nil, key: Bool = false, leaves: Bool = false, at points: [CGPoint], drags: Bool = false, _ view: some View) async {
    if key, staysOffScreen { return }
    let host = Host(rootView: AnyView(view))
    host.frame = CGRect(x: 0, y: 0, width: 620, height: 264)
    let frame = CGRect(origin: CGPoint(x: key ? 100 : 60_000, y: 0), size: host.frame.size)
    let window: NSWindow = key
        ? KeyWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        : NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    if key { window.makeKey() }
    await settle(0.5)
    if leaves { window.makeFirstResponder(nil); await settle(0.2) }
    func responder() -> String { window.firstResponder.map { $0 === window ? "window" : String(describing: type(of: $0)) } ?? "nil" }
    func send(_ type: NSEvent.EventType, _ point: CGPoint) {
        window.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: point.x, y: 264 - point.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
    }
    var log = ["key \(window.isKeyWindow) first \(responder())"]
    _ = host.take()
    for point in points {
        let before = wheel?.centered
        send(.leftMouseDown, point); pump(0.05); send(.leftMouseUp, point)
        await settle(0.7)
        let moved = wheel.map { $0.centered == before ? "" : " card \(before!)>\($0.centered)" } ?? ""
        log.append("(\(Int(point.x)),\(Int(point.y))) \(seen.take())\(moved) [\(host.take())]")
    }
    if drags, var at = points.last {
        let before = wheel?.position
        send(.leftMouseDown, at)
        for _ in 0..<12 { at.x -= 12; send(.leftMouseDragged, at); pump(0.012) }
        let moved = wheel.map { String(format: " by %.1f", $0.position - before!) } ?? ""
        send(.leftMouseUp, at)
        await settle(0.5)
        log.append("drag \(seen.take().split(separator: ",").reduce(into: [String]()) { if $0.last != String($1) { $0.append(String($1)) } }.joined(separator: ","))\(moved)")
    }
    log.append("then first \(responder())")
    print("  \(name): " + log.joined(separator: " | "))
    window.orderOut(nil)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let mode = arguments.first ?? "bare"
/// On a Mac someone is using: no window on screen, no keyboard taken.
let staysOffScreen = ProcessInfo.processInfo.environment["STAYS_OFF_SCREEN"] != nil
let share = arguments.dropFirst().compactMap { Int($0) }

@MainActor func run() async {
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(mode), reduce motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
    var cases: [() async -> Void] = []
    // The dial: 30 high in the middle (117...147), the next option 79 right.
    for x in [75.0, 77, 95] {
        for y in [120.0, 125, 132, 133, 139] {
            cases.append { let seen = Seen(); await check("\(mode) dial, once", seen, at: [CGPoint(x: 310 + x, y: y)], RealDial(seen: seen)) }
        }
    }
    for y in [132.0, 139] {
        cases.append { let seen = Seen(); await check("\(mode) dial, middle first", seen, at: [CGPoint(x: 310, y: y), CGPoint(x: 387, y: y), CGPoint(x: 310, y: y)], drags: true, RealDial(seen: seen)) }
        cases.append { let seen = Seen(); await check("\(mode) dial, key", seen, key: true, at: [CGPoint(x: 310, y: y), CGPoint(x: 387, y: y), CGPoint(x: 310, y: y)], drags: true, RealDial(seen: seen)) }
    }
    // The library: the wheel is at 42...160.
    for key in [false, true] {
        for field in Field.allCases {
            for taps in Taps.allCases where field == .focused || taps == .wheel || taps == .tap {
                cases.append {
                    let seen = Seen(), wheel = WheelModel(count: 20, centered: 5, spacing: 150, loops: true)
                    await check("\(mode) library, field \(field.rawValue), \(taps.rawValue)\(key ? ", key" : "")", seen, wheel: taps == .wheel ? wheel : nil, key: key, leaves: field == .left,
                                at: [CGPoint(x: 480, y: 101), CGPoint(x: 310, y: 101), CGPoint(x: 310, y: 130)], drags: true,
                                Page(wheel: wheel, seen: seen, field: field, taps: taps))
                }
            }
        }
    }
    for (index, one) in cases.enumerated() where index % share[1] == share[0] { await one() }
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
