import SwiftUI

/// A small screen to drag a window about on: each edge shows what it does,
/// and a click on one offers what else it could do.
struct SnapMap: View {
    @Binding var edges: SnapEdges
    var gaps = LayoutGaps()
    @State var place = Place.bottom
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

    struct Choice: Identifiable {
        let title: String
        let glyph: Glyph
        let isOn: Bool
        let choose: () -> Void
        var id: String { title }
    }

    enum Glyph { case layout(LayoutAction), columns(Int), nothing }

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
                    SnapChoiceRow(choice: choice)
                }
                if let hint {
                    Text(hint)
                        .font(SettingsMetrics.rowSubtitleFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: edges)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: place)
    }

    // MARK: What each place can do

    private var choices: [Choice] {
        func choice<T: Equatable>(_ title: String, _ glyph: Glyph, _ value: WritableKeyPath<SnapEdges, T>, _ new: T) -> Choice {
            Choice(title: title, glyph: glyph, isOn: edges[keyPath: value] == new) { edges[keyPath: value] = new }
        }
        return switch place {
        case .top:
            [choice("Fill the screen", .layout(.maximize), \.top, .maximize),
             choice("Fill the screen, or sixths from the corners", .layout(.topLeftSixth), \.top, .sixths),
             choice("Thirds", .columns(3), \.top, .thirds), choice("Fourths", .columns(4), \.top, .fourths),
             choice("Top half", .layout(.topHalf), \.top, .topHalf), choice("Nothing", .nothing, \.top, .off)]
        case .sides:
            [choice("Half", .layout(.leftHalf), \.sides, .half),
             choice("Half, or top and bottom halves near the corners", .layout(.topHalf), \.sides, .halves),
             choice("Nothing", .nothing, \.sides, .off)]
        case .corners:
            [choice("Quarter", .layout(.topLeft), \.corners, true), choice("Nothing", .nothing, \.corners, false)]
        case .bottom:
            [choice("Thirds", .columns(3), \.bottom, .thirds), choice("Fourths", .columns(4), \.bottom, .fourths),
             choice("Thirds, or sixths from the corners", .layout(.bottomLeftSixth), \.bottom, .sixths),
             choice("Bottom half", .layout(.bottomHalf), \.bottom, .bottomHalf), choice("Nothing", .nothing, \.bottom, .off)]
        }
    }

    /// The columns along the chosen edge.
    private var columns: Int? { place == .top ? edges.top.columns : (place == .bottom ? edges.bottom.columns : nil) }

    private var hint: String? {
        guard let columns else { return nil }
        return "Hold ⇧ for \(columns == 3 ? "fourths" : "thirds"). Slide along the edge to take up more than one."
    }

    // MARK: The picture

    private var map: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return ZStack(alignment: .topLeading) {
            PersonalizationWallpaper()
            if let columns, pointer == nil {
                ForEach(0..<columns, id: \.self) { column in
                    landing(CGRect(x: Double(column) / Double(columns), y: 0, width: 1 / Double(columns), height: 1))
                }
            } else if let action = pointer == nil ? resting : shown, let part = action.part {
                landing(part)
                    .transition(.opacity)
            }
            edgeMarks
            if let pointer { tinyWindow.offset(x: pointer.x - 23, y: pointer.y - 4) }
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

    /// What's dragged about, held by its title bar.
    private var tinyWindow: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return shape
            .fill(.black.opacity(0.55))
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.35)).frame(height: 6) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.5), lineWidth: 0.75))
            .frame(width: 46, height: 30)
            .allowsHitTesting(false)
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
        let next = Self.zone(point, edges, shown, swapsColumns: NSEvent.modifierFlags.contains(.shift))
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
            marks(.top, edges.top != .off, edges.top.columns).frame(width: long.width, height: thickness)
                .position(x: width / 2, y: inset + thickness / 2)
            marks(.bottom, edges.bottom != .off, edges.bottom.columns).frame(width: long.width, height: thickness)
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

    private func marks(_ place: Place, _ isOn: Bool, _ count: Int?) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<(count ?? 1), id: \.self) { _ in mark(place, isOn) }
        }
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

    static func zone(_ point: CGPoint, _ edges: SnapEdges, _ previous: LayoutAction?, swapsColumns: Bool = false) -> LayoutAction? {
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
        return SnapGeometry.zone(
            at: spot, screens: [screen], speed: 0, edges: edges, after: previous, swapsColumns: swapsColumns
        )
    }
}

/// Something a place can do, as a picture and its name.
private struct SnapChoiceRow: View {
    let choice: SnapMap.Choice

    var body: some View {
        Button(action: choice.choose) {
            HStack(spacing: 10) {
                Group {
                    switch choice.glyph {
                    case let .layout(action): LayoutGlyph(action: action, width: 28)
                    case let .columns(count): ColumnsGlyph(count: count, width: 28)
                    case .nothing: Image(systemName: "nosign").font(.system(size: 12)).frame(width: 28, height: 18)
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
