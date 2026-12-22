import SwiftUI

/// Window Layout's options: a small screen to try the edges on, the
/// shortcuts as pictures, and the rest behind one line.
struct WindowLayoutSettings: View {
    var module: WindowLayoutModule
    @Bindable var options: OptionBox<WindowLayoutOptions>
    var systemAlsoSnaps = false
    @State var showsMore = false

    var body: some View {
        SettingsPickerRow(
            "Snap when dragged to an edge", selection: $options.value.snap, style: .segmented,
            segments: [
                SettingsSegment(.always, "Always"), SettingsSegment(.withOption, "Holding ⌥"), SettingsSegment(.off, "Off"),
            ]
        )
        if options.value.snap != .off {
            if systemAlsoSnaps {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                        .accessibilityHidden(true)
                    Text("macOS snaps windows at the edges too. Turn off its tiling in Desktop & Dock to use this instead.")
                        .font(SettingsMetrics.rowSubtitleFont)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Open…") { NSWorkspace.shared.open(SystemTiling.settingsURL) }
                        .accessibilityLabel("Open Desktop & Dock settings")
                }
                .padding(.bottom, 10)
            }
            SnapMap(edges: $options.value.edges, gaps: options.value.gaps)
                .padding(.bottom, 14)
        }
        SettingsRowDivider()
        LayoutShortcutGrid(module: module)
        SettingsRowDivider()
        SettingsToggleRow(
            "Drag windows from anywhere",
            subtitle: "Hold \(options.value.modifiers.symbols) and drag to move. Add ⇧, or use the right button, to resize.",
            isOn: $options.value.gesture
        )
        if options.value.gesture {
            SettingsPickerRow("Hold", selection: $options.value.modifiers, style: .segmented, segments:
                GestureModifiers.allCases.map { SettingsSegment($0, $0.symbols) })
            SettingsToggleRow("Bring the window to the front", isOn: $options.value.gestureRaises)
        }
        SettingsRowDivider()
        gapRow("Space between windows", subtitle: nil, Binding(
            get: { options.value.gaps.inner },
            set: { gap in
                // Even all round, until the edges are given their own.
                let isEven = options.value.gaps.inner == options.value.gaps.outer
                options.value.gaps = LayoutGaps(inner: gap, outer: isEven ? gap : options.value.gaps.outer)
            }
        ))
        SettingsRowDivider()
        SettingsMoreRow("Fine tuning and exceptions", isOpen: $showsMore) {
            gapRow("Space at the screen's edges", subtitle: nil, $options.value.gaps.outer)
            SettingsPickerRow("Same shortcut again", subtitle: "For the halves.", selection: $options.value.repeats, segments: [
                SettingsSegment(.resize, "½, ⅔, ⅓"), SettingsSegment(.nextDisplay, "Next display"),
                SettingsSegment(.nothing, "Does nothing"),
            ])
            SettingsToggleRow("Give back the old size when dragged away", isOn: $options.value.restoresSize)
            SettingsToggleRow("Tap the trackpad as a window finds its place", isOn: $options.value.taps)
            WindowAppListRow(title: "Except", subtitle: "These apps' windows stay where they are.", apps: $options.value.excluded)
            ToolShortcutRow(
                title: "Show the picker", subtitle: "The same as Arrange in the Tools tab.",
                name: "windowLayout.\(WindowLayoutModule.pickerAction)", shortcut: module.shortcuts[WindowLayoutModule.pickerAction]
            ) { module.setShortcut($0, for: WindowLayoutModule.pickerAction) }
        }
    }

    private func gapRow(_ title: String, subtitle: String?, _ gap: Binding<CGFloat>) -> some View {
        SettingsPickerRow(title, subtitle: subtitle, selection: Binding(
            get: { WindowLayoutOptions.gapChoices.min { abs($0 - gap.wrappedValue) < abs($1 - gap.wrappedValue) } ?? 0 },
            set: { gap.wrappedValue = $0 }
        ), segments: WindowLayoutOptions.gapChoices.map { SettingsSegment($0, $0 == 0 ? "None" : "\(Int($0)) pt") })
    }
}

// MARK: - The edges

/// A small screen to drag a window about on: each edge shows what it does,
/// and a click on one offers what else it could do.
struct SnapMap: View {
    @Binding var edges: SnapEdges
    var gaps = LayoutGaps()
    @State var place = Place.top
    @State private var pointer: CGPoint?
    @State private var shown: LayoutAction?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Place: CaseIterable, Hashable {
        case top, sides, corners, bottom

        var title: String {
            switch self {
            case .top: "Top edge"
            case .sides: "Left and right edges"
            case .corners: "Corners"
            case .bottom: "Bottom edge"
            }
        }
    }

    private struct Choice: Identifiable {
        let title: String
        let glyph: LayoutAction?
        let isOn: Bool
        let choose: () -> Void
        var id: String { title }
    }

    static let size = CGSize(width: 248, height: 155)
    /// The real screen it stands for, so what it shows is what happens.
    private static let screen = WindowScreen(
        id: 0, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
    )
    private static let border: CGFloat = 10
    /// How near an edge of the picture counts as at it.
    private static let reach: CGFloat = 20
    /// As long as the marks for it.
    private static let shortSide: CGFloat = 24

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            map
            VStack(alignment: .leading, spacing: 6) {
                Picker("Edge", selection: $place) {
                    ForEach(Place.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                ForEach(choices) { choice in
                    Button(action: choice.choose) {
                        HStack(spacing: 10) {
                            Group {
                                if let glyph = choice.glyph {
                                    LayoutGlyph(action: glyph, width: 28)
                                } else {
                                    Image(systemName: "nosign").font(.system(size: 12)).frame(width: 28, height: 18)
                                }
                            }
                            .foregroundStyle(choice.isOn ? SettingsTheme.accent : SettingsTheme.paper.opacity(0.6))
                            Text(choice.title)
                                .font(.system(size: 12.5, weight: choice.isOn ? .semibold : .regular))
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            if choice.isOn {
                                Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(SettingsTheme.accent)
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                        .background {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(SettingsTheme.paper.opacity(choice.isOn ? 0.1 : 0.04))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(choice.isOn ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: edges)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: place)
    }

    // MARK: What each place can do

    private var choices: [Choice] {
        func choice<T: Equatable>(_ title: String, _ glyph: LayoutAction?, _ value: WritableKeyPath<SnapEdges, T>, _ new: T) -> Choice {
            Choice(title: title, glyph: glyph, isOn: edges[keyPath: value] == new) { edges[keyPath: value] = new }
        }
        return switch place {
        case .top:
            [choice("Fill the screen", .maximize, \.top, .maximize), choice("Top half", .topHalf, \.top, .topHalf),
             choice("Nothing", nil, \.top, .off)]
        case .sides:
            [choice("Half", .leftHalf, \.sides, .half),
             choice("Half, or top and bottom halves near the corners", .topHalf, \.sides, .halves),
             choice("Nothing", nil, \.sides, .off)]
        case .corners:
            [choice("Quarter", .topLeft, \.corners, true), choice("Nothing", nil, \.corners, false)]
        case .bottom:
            [choice("Thirds, or two thirds dragged across", .centerThird, \.bottom, .thirds),
             choice("Bottom half", .bottomHalf, \.bottom, .bottomHalf), choice("Nothing", nil, \.bottom, .off)]
        }
    }

    // MARK: The picture

    private var map: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return ZStack(alignment: .topLeading) {
            PersonalizationWallpaper()
            if let action = pointer == nil ? resting : shown, let part = action.part {
                landing(part)
                    .transition(.opacity)
            }
            edgeMarks
            if let pointer {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(.black.opacity(0.55))
                    .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.35)).frame(height: 6) }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.5), lineWidth: 0.75))
                    .frame(width: 46, height: 30)
                    .offset(x: pointer.x - 23, y: pointer.y - 4)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(SettingsTheme.paper.opacity(0.25), lineWidth: 1))
        .contentShape(shape)
        .onContinuousHover { phase in
            switch phase {
            case let .active(point): move(to: point)
            case .ended:
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) { shown = nil }
                pointer = nil
            }
        }
        .gesture(SpatialTapGesture().onEnded { tap in
            if let place = Self.place(at: tap.location) { self.place = place }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Screen edges")
        .accessibilityValue(choices.first(where: \.isOn).map { "\(place.title): \($0.title)" } ?? "")
    }

    /// Shown while nobody's trying it out: what the chosen place does.
    private var resting: LayoutAction? {
        switch place {
        case .top: Self.zone(CGPoint(x: Self.size.width / 2, y: 0), edges, nil)
        case .sides: Self.zone(CGPoint(x: 0, y: Self.size.height / 2), edges, nil)
        case .corners: Self.zone(.zero, SnapEdges(top: .off, sides: .off, corners: edges.corners), nil)
        case .bottom: Self.zone(CGPoint(x: Self.size.width / 2, y: Self.size.height), edges, nil)
        }
    }

    private func move(to point: CGPoint) {
        pointer = point
        let next = Self.zone(point, edges, shown)
        guard next != shown else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) { shown = next }
    }

    /// The part a window would take, with the gaps to scale.
    private func landing(_ part: CGRect) -> some View {
        // Inside the marks along the edges.
        let scale = (Self.size.width - Self.border * 2) / Self.screen.frame.width
        let frame = LayoutGeometry.frame(of: part, in: Self.screen.visibleFrame, gaps: gaps)
        return RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(.white.opacity(0.28))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
            .padding(2)
            .frame(width: frame.width * scale, height: frame.height * scale)
            .offset(x: frame.minX * scale + Self.border, y: frame.minY * scale + Self.border)
            .allowsHitTesting(false)
    }

    /// Lit where a window snaps, faint where it doesn't.
    private var edgeMarks: some View {
        let thickness: CGFloat = 5, corner: CGFloat = 15, inset: CGFloat = 4
        let (width, height) = (Self.size.width, Self.size.height)
        let long = CGSize(width: width - (corner + inset) * 2 - 12, height: height - (corner + inset) * 2 - 12)
        return ZStack {
            mark(.top, edges.top != .off).frame(width: long.width, height: thickness).position(x: width / 2, y: inset + thickness / 2)
            mark(.bottom, edges.bottom != .off).frame(width: long.width, height: thickness)
                .position(x: width / 2, y: height - inset - thickness / 2)
            ForEach([inset + thickness / 2, width - inset - thickness / 2], id: \.self) { x in
                VStack(spacing: 4) {
                    if edges.sides == .halves { mark(.sides, true).frame(height: long.height * 0.2) }
                    mark(.sides, edges.sides != .off)
                    if edges.sides == .halves { mark(.sides, true).frame(height: long.height * 0.2) }
                }
                .frame(width: thickness, height: long.height)
                .position(x: x, y: height / 2)
                ForEach([inset + corner / 2, height - inset - corner / 2], id: \.self) { y in
                    mark(.corners, edges.corners).frame(width: thickness * 1.6, height: thickness * 1.6)
                        .position(x: x < width / 2 ? inset + thickness * 0.8 : width - inset - thickness * 0.8,
                                  y: y < height / 2 ? inset + thickness * 0.8 : height - inset - thickness * 0.8)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func mark(_ place: Place, _ isOn: Bool) -> some View {
        Capsule()
            .fill(isOn ? Color.white : .white.opacity(0.28))
            .opacity(self.place == place ? 1 : 0.62)
            .shadow(color: .black.opacity(0.35), radius: 1.5)
            .overlay {
                if self.place == place { Capsule().strokeBorder(SettingsTheme.accent, lineWidth: 1.5).padding(-2.5) }
            }
    }

    // MARK: From the picture to a screen

    /// The edge a point is at; nil in the middle.
    static func place(at point: CGPoint) -> Place? {
        let side = point.x <= reach || point.x >= size.width - reach
        let end = point.y <= reach || point.y >= size.height - reach
        if side, end { return .corners }
        if side { return .sides }
        return end ? (point.y <= reach ? .top : .bottom) : nil
    }

    static func zone(_ point: CGPoint, _ edges: SnapEdges, _ previous: LayoutAction?) -> LayoutAction? {
        guard place(at: point) != nil else { return nil }
        func snapped(_ value: CGFloat, _ length: CGFloat) -> CGFloat {
            value <= reach ? 0 : (value >= length - reach ? length : value)
        }
        var spot = CGPoint(
            x: snapped(point.x, size.width) * (screen.frame.width / size.width),
            y: snapped(point.y, size.height) * (screen.frame.height / size.height)
        )
        // True to scale, the stretch beside a corner would be a hair wide.
        if edges.sides == .halves, place(at: point) == .sides {
            let near = SnapGeometry.shortSide / 2
            if point.y < reach + shortSide { spot.y = near }
            if point.y > size.height - reach - shortSide { spot.y = screen.frame.height - near }
        }
        return SnapGeometry.zone(at: spot, screens: [screen], speed: 0, edges: edges, after: previous)
    }
}

// MARK: - Shortcuts

/// Every layout as a picture with its keys under it; a click records new
/// ones.
struct LayoutShortcutGrid: View {
    var module: WindowLayoutModule
    @State var showsAll = false

    static let common: [LayoutAction] = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize, .topLeft, .topRight, .bottomLeft, .bottomRight, .center,
        .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds,
    ]
    static var others: [LayoutAction] { LayoutAction.allCases.filter { !common.contains($0) } }

    private var center: ToolShortcutCenter { .shared }

    var body: some View {
        let hasAny = LayoutAction.allCases.contains { module.shortcuts[$0.rawValue] != nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SettingsRowLabel(
                    title: "Shortcuts",
                    subtitle: hasAny ? "Click a layout to give it other keys." : "Click a layout and press its keys, or start with the usual set."
                )
                Spacer(minLength: 8)
                if hasAny {
                    Button("Clear All", action: module.clearShortcuts)
                }
                Button("Use ⌃⌥ Set", action: module.useSuggestedShortcuts)
                    .help("⌃⌥ with the arrows, U I J K, D F G, Return and more. Keys you've set stay.")
                    .disabled(!LayoutAction.allCases.contains { $0.suggestedShortcut != nil && module.shortcuts[$0.rawValue] == nil })
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(Self.common + (showsAll ? Self.others : [])) { action in
                    LayoutShortcutCell(module: module, action: action)
                }
            }
            Button(showsAll ? "Show Fewer" : "\(Self.others.count) More Layouts") {
                withAnimation(.smooth(duration: 0.22)) { showsAll.toggle() }
            }
            if let note {
                Label(note, systemImage: "exclamationmark.circle.fill")
                    .font(SettingsMetrics.rowSubtitleFont)
                    .foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
            }
        }
        .padding(.vertical, 16)
    }

    /// Why a combination can't be used.
    private var note: String? {
        if center.recording?.hasPrefix("windowLayout.") == true, let refused = center.refusedForSystem {
            return "macOS uses \(refused.label). Pick another."
        }
        let taken = LayoutAction.allCases.filter { center.conflicts.contains("windowLayout.\($0.rawValue)") }
        guard let first = taken.first else { return nil }
        return taken.count == 1
            ? "Another app already uses the keys for \(first.title.lowercased())."
            : "Another app already uses the keys for \(taken.count) of these."
    }
}

private struct LayoutShortcutCell: View {
    var module: WindowLayoutModule
    let action: LayoutAction
    @State private var isHovered = false

    private var center: ToolShortcutCenter { .shared }
    private var name: String { "windowLayout.\(action.rawValue)" }

    var body: some View {
        let shortcut = module.shortcuts[action.rawValue]
        let isRecording = center.recording == name
        let isTaken = center.conflicts.contains(name)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button {
            if isRecording { center.stopRecording(name) } else { center.record(name) { module.setShortcut($0, for: action.rawValue) } }
        } label: {
            VStack(spacing: 7) {
                LayoutGlyph(action: action, width: 36)
                    .foregroundStyle(SettingsTheme.paper.opacity(shortcut == nil && !isRecording ? 0.55 : 1))
                Text(isRecording ? "Press keys…" : shortcut?.label ?? (isHovered ? "Record…" : action.title))
                    .font(.system(size: 11, weight: shortcut == nil ? .regular : .semibold))
                    .foregroundStyle(isTaken ? AnyShapeStyle(IslandDesignPalette.Status.waitingAggregate)
                        : AnyShapeStyle(.primary.opacity(shortcut == nil ? 0.5 : 0.9)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 66)
            .background(shape.fill(SettingsTheme.paper.opacity(isRecording ? 0.16 : isHovered ? 0.1 : 0.05)))
            .overlay(shape.strokeBorder(isRecording ? SettingsTheme.accent : SettingsTheme.paper.opacity(0.08), lineWidth: isRecording ? 1.5 : 0.75))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if shortcut != nil, isHovered, !isRecording {
                Button { module.setShortcut(nil, for: action.rawValue) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(5)
                .accessibilityLabel("Clear \(action.title) shortcut")
            }
        }
        .onHover { isHovered = $0 }
        .help(action.title)
        .accessibilityLabel("\(action.title) shortcut")
        .accessibilityValue(shortcut?.label ?? "None")
        .onDisappear { center.stopRecording(name) }
    }
}
