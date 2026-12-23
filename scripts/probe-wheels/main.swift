// The notch editor's real wheels, and copies with one part left out at a
// time, clicked and dragged. Arguments: which share of the cases, of how many.
import AppKit
import SwiftUI

enum NotchHaptics { enum Kind { case buttons }; static func play(_ kind: Kind) {} }

@MainActor final class Seen { var taps = 0; var picks = 0 }

extension View {
    @ViewBuilder func when(_ isOn: Bool, _ change: (Self) -> some View) -> some View {
        if isOn { change(self) } else { self }
    }
}

struct RealDial: View {
    let seen: Seen
    @State private var choice = 0
    var body: some View {
        RollDial("Show", options: [(0, "A"), (1, "B")], selection: Binding(get: { choice }, set: { choice = $0; seen.picks += 1 }))
    }
}

/// `RollDial`'s body, less `without`.
struct Dial: View {
    let wheel: WheelModel, seen: Seen, without: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func has(_ part: String) -> Bool { part != without }
    var body: some View {
        let position = wheel.position, middle = Int(position.rounded())
        ZStack {
            if has("fill") { Capsule().fill(.white.opacity(0.13)).frame(width: 86, height: 24) }
            ForEach(middle - 2...middle + 2, id: \.self) { place in
                if let index = wheel.card(at: place) {
                    let away = Double(place) - position
                    Text(["A", "B"][index]).frame(width: 76, height: 30).contentShape(Rectangle())
                        .when(has("scale")) { $0.scaleEffect(reduceMotion ? 1 : 0.9) }
                        .offset(x: away * 84 * 0.94)
                        .when(has("opacity")) { $0.opacity(abs(away) < 1.9 ? 1 : 0) }
                        .onTapGesture { seen.taps += 1; wheel.spin(toPlace: place) }
                }
            }
        }
        .frame(width: 244, height: 30)
        .when(has("shape")) { $0.contentShape(Capsule()) }
        .when(has("drag")) { $0.modifier(WheelDrag(wheel: wheel)) }
        .when(has("mask")) { $0.mask { LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .leading, endPoint: .trailing) } }
        .when(has("background")) { $0.background(.black.opacity(0.28), in: Capsule()) }
        .when(has("overlay")) { $0.overlay { Capsule().strokeBorder(.white.opacity(0.09), lineWidth: 0.75) } }
        .when(has("input")) { $0.background { WheelInput(wheel: wheel) } }
        .onAppear { wheel.skipsMotion = reduceMotion }
        .when(has("element")) { $0.accessibilityElement(children: .ignore).accessibilityLabel("Show").accessibilityValue("A") }
        .when(has("adjustable")) { $0.accessibilityAdjustableAction { wheel.step(by: $0 == .increment ? 1 : -1) } }
    }
}

/// The library's wheel with parts of what's around it.
struct Library: View {
    let wheel: WheelModel, seen: Seen, with: Set<String>
    @State private var text = ""
    @FocusState private var isSearching: Bool
    var body: some View {
        VStack(spacing: 10) {
            if with.contains("search") { TextField("Search", text: $text).textFieldStyle(.plain).focused($isSearching).frame(height: 30) }
            DrumWheel(wheel: wheel, ids: Array(0..<20), cardSize: CGSize(width: 172, height: 118), onPick: { _ in seen.picks += 1 }) { id in
                Text("\(id)").frame(width: 172, height: 118).background(.gray)
            }
            .when(with.contains("element")) { $0.accessibilityElement(children: .ignore).accessibilityLabel("Library").accessibilityValue("1") }
            .when(with.contains("adjustable")) { $0.accessibilityAdjustableAction { wheel.step(by: $0 == .increment ? 1 : -1) } }
        }
        .background { WheelInput(wheel: wheel) }
        .onAppear { isSearching = with.contains("search") }
    }
}

@MainActor func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@MainActor func settle(_ seconds: Double) async {
    try? await Task.sleep(for: .seconds(seconds))
    for _ in 0..<4 { pump(0.02); try? await Task.sleep(for: .milliseconds(1)) }
}

/// Clicks the middle and what's right of it, then drags left.
@MainActor func check(_ name: String, _ wheel: WheelModel, _ seen: Seen, reach: Double, reduced: Bool?, _ view: some View) async {
    let sized = view.frame(width: 620, height: 264)
    let host = NSHostingView(rootView: reduced.map { AnyView(sized.environment(\._accessibilityReduceMotion, $0)) } ?? AnyView(sized))
    host.frame = CGRect(x: 0, y: 0, width: 620, height: 264)
    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 60_000, y: 0), size: host.frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    await settle(0.4)
    func send(_ type: NSEvent.EventType, _ x: CGFloat) {
        window.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 125), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
    }
    var log: [String] = []
    for (what, at) in [("middle", 310.0), ("right", 310 + reach)] {
        send(.leftMouseDown, at); pump(0.05); send(.leftMouseUp, at)
        await settle(0.6)
        log.append("\(what): taps \(seen.taps) picks \(seen.picks) card \(wheel.centered)")
    }
    var at = 380.0
    let before = wheel.position
    send(.leftMouseDown, at)
    for _ in 0..<12 { at -= reach / 11; send(.leftMouseDragged, at); pump(0.012) }
    log.append("dragged by \(String(format: "%.1f", wheel.position - before))")
    send(.leftMouseUp, at)
    await settle(0.3)
    print("  \(name): " + log.joined(separator: " | "))
    window.orderOut(nil)
}

let share = CommandLine.arguments.dropFirst().compactMap { Int($0) }

@MainActor func run() async {
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), reduce motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
    var cases: [() async -> Void] = []
    for reduced in [nil, false, true] as [Bool?] {
        let motion = reduced.map { $0 ? " (told: reduced)" : " (told: full motion)" } ?? ""
        cases.append { let seen = Seen(); await check("real dial\(motion)", WheelModel(count: 2, spacing: 84, loops: true), seen, reach: 77, reduced: reduced, RealDial(seen: seen)) }
        cases.append { let seen = Seen(), wheel = WheelModel(count: 2, spacing: 84, loops: true); await check("dial copy, whole\(motion)", wheel, seen, reach: 77, reduced: reduced, Dial(wheel: wheel, seen: seen, without: "")) }
    }
    for part in ["fill", "scale", "opacity", "shape", "drag", "mask", "background", "overlay", "input", "element", "adjustable"] {
        cases.append { let seen = Seen(), wheel = WheelModel(count: 2, spacing: 84, loops: true); await check("dial copy, no \(part)", wheel, seen, reach: 77, reduced: nil, Dial(wheel: wheel, seen: seen, without: part)) }
    }
    for with in [[], ["search"], ["element"], ["adjustable"], ["element", "adjustable"], ["search", "element", "adjustable"]] as [Set<String>] {
        cases.append { let seen = Seen(), wheel = WheelModel(count: 20, centered: 5, spacing: 150, loops: true); await check("library with \(with.sorted())", wheel, seen, reach: 170, reduced: nil, Library(wheel: wheel, seen: seen, with: with)) }
    }
    for (index, one) in cases.enumerated() where index % share[1] == share[0] { await one() }
    fflush(stdout)
    exit(0)
}

setvbuf(stdout, nil, _IOLBF, 0)
Task { @MainActor in await run() }
while true { RunLoop.main.run(until: Date().addingTimeInterval(1)) }
