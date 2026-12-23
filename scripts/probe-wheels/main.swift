// Which shapes have a line that takes no clicks, what makes a window with a
// text field take them, and the dial as it is now. Argument: which share of
// the cases, of how many.
import AppKit
import SwiftUI

enum NotchHaptics { enum Kind { case buttons }; static func play(_ kind: Kind) {} }
@MainActor final class Seen { var count = 0 }

struct FixedDial: View {
    let seen: Seen
    @State private var choice = 0
    var body: some View {
        RollDial("Show", options: [(0, "Amount"), (1, "Percent")], selection: Binding(get: { choice }, set: { choice = $0; seen.count += 1 }))
    }
}
struct Field: View {
    let seen: Seen
    @State private var text = ""
    @FocusState private var isFocused: Bool
    var body: some View {
        VStack(spacing: 10) {
            TextField("Search", text: $text).textFieldStyle(.plain).focused($isFocused).frame(height: 30)
            Color.gray.contentShape(Rectangle()).onTapGesture { seen.count += 1 }
        }.onAppear { isFocused = true }
    }
}
final class SaysKey: NSWindow { override var isKeyWindow: Bool { true } }
final class CanBeKey: NSPanel { override var canBecomeKey: Bool { true } }
final class KeyOnClick: NSHostingView<AnyView> {
    var takesKey = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if takesKey { window?.makeKey() }; super.mouseDown(with: event) }
}
let staysOffScreen = ProcessInfo.processInfo.environment["STAYS_OFF_SCREEN"] != nil

@MainActor func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@MainActor func settle(_ seconds: Double) async {
    try? await Task.sleep(for: .seconds(seconds))
    for _ in 0..<3 { pump(0.02); try? await Task.sleep(for: .milliseconds(1)) }
}

/// Clicks `view` at `x` on every line it has; says which took nothing.
@MainActor func check(_ name: String, _ seen: Seen, size: CGSize, x: CGFloat, lines: [CGFloat], window made: NSWindow? = nil, takesKey: Bool = false, _ view: some View) async {
    let host = KeyOnClick(rootView: AnyView(view.frame(width: size.width, height: size.height)))
    host.takesKey = takesKey
    host.frame = CGRect(origin: .zero, size: size)
    let window = made ?? NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.setFrame(CGRect(origin: CGPoint(x: takesKey ? 100 : 60_000, y: 0), size: size), display: false)
    window.contentView = host
    window.orderFrontRegardless()
    await settle(0.4)
    var dead: [String] = []
    for y in lines {
        let before = seen.count
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: size.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
            pump(0.03)
        }
        await settle(0.12)
        if seen.count == before { dead.append("\(y)") }
    }
    print("  \(name): " + (dead.isEmpty ? "all \(lines.count) lines work, height \(size.height)" : "dead at \(dead.joined(separator: " ")) of \(lines.count) lines, height \(size.height)"))
    window.orderOut(nil)
}
func lines(_ height: CGFloat) -> [CGFloat] { [2, 5].map { $0 } + [-2, -1, -0.5, 0, 0.5, 1, 2].map { height / 2 + $0 } + [height - 5, height - 2] }

let share = CommandLine.arguments.dropFirst().compactMap { Int($0) }

@MainActor func run() async {
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), reduce motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
    var cases: [() async -> Void] = []
    let shapes: [(String, AnyShape)] = [("Capsule", AnyShape(Capsule())), ("Capsule circular", AnyShape(Capsule(style: .circular))), ("Circle", AnyShape(Circle())),
                                       ("RoundedRectangle 8", AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous))), ("Rectangle", AnyShape(Rectangle()))]
    if share[0] == 0 {
        for (name, shape) in shapes {
            for height in [23.0, 24, 26, 30] {
                let size = CGSize(width: name == "Circle" ? height : 100, height: height), path = shape.path(in: CGRect(origin: .zero, size: size))
                let missing = lines(height).filter { !path.contains(CGPoint(x: size.width / 2, y: $0)) }
                let stroked = Path(path.cgPath.copy(strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter, miterLimit: 10)).contains(CGPoint(x: size.width / 2, y: height / 2))
                print("  path \(name) \(height): missing \(missing), outline has its middle \(stroked)")
            }
        }
    }
    for height in [23.0, 24, 30] {
        let size = CGSize(width: 200, height: height)
        for (name, shape) in shapes where name != "Circle" {
            cases.append { let seen = Seen(); await check("tap, contentShape \(name)", seen, size: size, x: 130, lines: lines(height), Color.gray.contentShape(shape).onTapGesture { seen.count += 1 }) }
            cases.append { let seen = Seen(); await check("tap, under outline \(name)", seen, size: size, x: 130, lines: lines(height), Color.gray.contentShape(Rectangle()).onTapGesture { seen.count += 1 }.overlay { shape.stroke(.white, lineWidth: 1) }) }
            cases.append { let seen = Seen(); await check("button, contentShape \(name)", seen, size: size, x: 130, lines: lines(height), Button { seen.count += 1 } label: { Color.gray.contentShape(shape) }.buttonStyle(.plain)) }
            cases.append { let seen = Seen(); await check("button, shape filled \(name)", seen, size: size, x: 130, lines: lines(height), Button { seen.count += 1 } label: { Text("Go").frame(width: 200, height: height).background(.gray, in: shape).contentShape(shape) }.buttonStyle(.plain)) }
        }
        cases.append { let seen = Seen(); await check("tap, under strokeBorder Capsule", seen, size: size, x: 130, lines: lines(height), Color.gray.contentShape(Rectangle()).onTapGesture { seen.count += 1 }.overlay { Capsule().strokeBorder(.white.opacity(0.09), lineWidth: 0.75) }) }
        cases.append { let seen = Seen(); await check("tap, contentShape bare Capsule", seen, size: size, x: 130, lines: lines(height), Color.gray.contentShape(Capsule()).onTapGesture { seen.count += 1 }) }
        cases.append { let seen = Seen(); await check("button, contentShape bare Capsule", seen, size: size, x: 130, lines: lines(height), Button { seen.count += 1 } label: { Text("Go").frame(width: 200, height: height).contentShape(Capsule()) }.buttonStyle(.plain)) }
        let square = CGSize(width: height, height: height)
        cases.append { let seen = Seen(); await check("button, contentShape Circle", seen, size: square, x: height / 2, lines: lines(height), Button { seen.count += 1 } label: { Color.gray.contentShape(Circle()) }.buttonStyle(.plain)) }
    }
    // The options take turns: each click on the one at the side changes it.
    cases.append { let seen = Seen(); await check("dial as it is now", seen, size: RollDial<Int>.size, x: 122 + 77, lines: lines(30), FixedDial(seen: seen)) }
    let page = CGSize(width: 300, height: 160)
    cases.append { let seen = Seen(); await check("field, plain window", seen, size: page, x: 150, lines: [60, 100, 140], Field(seen: seen)) }
    cases.append { let seen = Seen(); await check("field, window that says it's key", seen, size: page, x: 150, lines: [60, 100, 140], window: SaysKey(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false), Field(seen: seen)) }
    if !staysOffScreen {
        cases.append { let seen = Seen(); await check("field, takes the keyboard when clicked, like the notch", seen, size: page, x: 150, lines: [60, 100, 140], window: CanBeKey(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false), takesKey: true, Field(seen: seen)) }
    }
    for (index, one) in cases.enumerated() where index % share[1] == share[0] { await one() }
    fflush(stdout)
    exit(0)
}

setvbuf(stdout, nil, _IOLBF, 0)
Task { @MainActor in await run() }
while true { RunLoop.main.run(until: Date().addingTimeInterval(1)) }
