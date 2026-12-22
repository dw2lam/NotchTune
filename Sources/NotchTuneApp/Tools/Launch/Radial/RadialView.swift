// Ported from Vorssaint (Sources/Vorssaint/UI/RadialMenu/RadialMenuView.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import SwiftUI

struct RadialMenuView: View {
    let session: RadialSession

    var body: some View {
        RadialWheel(
            slices: session.current?.slices ?? [], tint: session.current?.ring.tint ?? .paper,
            highlighted: session.highlighted, title: session.current?.ring.name ?? "",
            isSubring: session.isSubring, isOpen: session.isOpen
        )
        .id(session.levels.count)
        .contentShape(Rectangle())
        .onTapGesture { session.click() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Radial menu")
    }
}

/// The wheel itself: a dark disc, a chip per action, and a middle that names
/// what's pointed at.
struct RadialWheel: View {
    let slices: [RadialSlice]
    let tint: RadialTint
    var highlighted: Int?
    var title = ""
    var isSubring = false
    var isOpen = true
    /// Settings shows a still wheel.
    var isStill = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Kept past a full turn, so the step from the last slice to the first is
    /// one step on and not a spin all the way back.
    @State private var wedgeAngle = 0.0
    @State private var showsWedge = false

    private var animates: Bool { !reduceMotion && !isStill }

    var body: some View {
        ZStack {
            disc
            wedge
            ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                RadialChip(
                    slice: slice, tint: tint.color, isHighlighted: highlighted == index,
                    direction: RadialGeometry.unit(index, count: slices.count),
                    delay: slices.count > 1 ? 0.12 * Double(index) / Double(slices.count - 1) : 0,
                    isOpen: isOpen, animates: animates
                )
            }
            hub
        }
        .frame(width: RadialLayout.panelSize, height: RadialLayout.panelSize)
        .scaleEffect(isOpen || !animates ? 1 : 0.9)
        .opacity(isOpen ? 1 : 0)
        .animation(animates ? (isOpen ? .spring(response: 0.25, dampingFraction: 0.86) : .easeIn(duration: 0.12)) : nil, value: isOpen)
        .onChange(of: highlighted, initial: true) { old, new in moveWedge(from: old, to: new) }
        .foregroundStyle(V6Palette.paper)
    }

    private var disc: some View {
        Circle()
            .fill(Color(red: 0.075, green: 0.072, blue: 0.068).opacity(0.97))
            .overlay {
                Circle().strokeBorder(
                    LinearGradient(
                        colors: [V6Palette.paper.opacity(0.26), V6Palette.paper.opacity(0.07)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
            .overlay { guides }
            .frame(width: RadialLayout.diameter, height: RadialLayout.diameter)
            .shadow(color: .black.opacity(0.5), radius: 22, y: 8)
    }

    /// A hairline between slices: it's what makes the whole wedge read as the
    /// target, not just its icon.
    private var guides: some View {
        let length = RadialLayout.diameter / 2 - RadialLayout.deadZone - 16
        return ForEach(0..<(slices.count > 1 ? slices.count : 0), id: \.self) { index in
            Capsule()
                .fill(V6Palette.paper.opacity(0.07))
                .frame(width: 1, height: length)
                .offset(y: -(RadialLayout.deadZone + 8 + length / 2))
                .rotationEffect(.radians(2 * .pi * (Double(index) + 0.5) / Double(slices.count)))
        }
    }

    private var wedge: some View {
        RadialWedge(angle: wedgeAngle, width: 2 * .pi / Double(max(slices.count, 1)))
            .fill(RadialGradient(
                colors: [tint.color.opacity(0.03), tint.color.opacity(0.24)], center: .center,
                startRadius: RadialLayout.deadZone, endRadius: RadialLayout.diameter / 2
            ))
            .opacity(showsWedge ? 1 : 0)
    }

    private func moveWedge(from old: Int?, to new: Int?) {
        guard let new, !slices.isEmpty else {
            withAnimation(animates ? .easeOut(duration: 0.12) : nil) { showsWedge = false }
            return
        }
        let target = 2 * .pi * Double(new) / Double(slices.count)
        if showsWedge {
            // The short way round.
            let step = (target - wedgeAngle).remainder(dividingBy: 2 * .pi)
            withAnimation(animates ? .spring(response: 0.2, dampingFraction: 0.86) : nil) { wedgeAngle += step }
        } else {
            wedgeAngle = target
            withAnimation(animates ? .easeOut(duration: 0.12) : nil) { showsWedge = true }
        }
    }

    private var hub: some View {
        ZStack {
            Circle().fill(V6Palette.paper.opacity(0.055))
            if let highlighted, slices.indices.contains(highlighted) {
                Text(slices[highlighted].title)
                    .font(.system(size: 11, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 7)
            } else if isSubring {
                VStack(spacing: 3) {
                    Image(systemName: "chevron.backward").font(.system(size: 13, weight: .semibold))
                    Text("Back").font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(V6Palette.paper.opacity(0.6))
            } else {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.45))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 7)
            }
        }
        .frame(width: RadialLayout.hubDiameter, height: RadialLayout.hubDiameter)
        .accessibilityHidden(true)
    }
}

private struct RadialChip: View {
    let slice: RadialSlice
    let tint: Color
    let isHighlighted: Bool
    let direction: CGPoint
    let delay: Double
    let isOpen: Bool
    let animates: Bool
    @State private var hasArrived = false

    private var isOut: Bool { hasArrived || !animates }

    var body: some View {
        ZStack {
            Circle().fill(isHighlighted ? tint.opacity(0.95) : Color(red: 0.16, green: 0.155, blue: 0.145))
            Circle().strokeBorder(V6Palette.paper.opacity(isHighlighted ? 0 : 0.1), lineWidth: 0.75)
            icon
        }
        .frame(width: RadialLayout.chipSize, height: RadialLayout.chipSize)
        .scaleEffect(isHighlighted && animates ? 1.12 : 1)
        .animation(animates ? .spring(response: 0.24, dampingFraction: 0.72) : nil, value: isHighlighted)
        .scaleEffect(isOut ? 1 : 0.4)
        .opacity(isOut ? 1 : 0)
        .offset(
            x: direction.x * (isOut ? RadialLayout.chipRadius : 10),
            y: -direction.y * (isOut ? RadialLayout.chipRadius : 10)
        )
        .onAppear { if isOpen { arrive() } }
        .onChange(of: isOpen) { _, open in
            if open { arrive() } else { hasArrived = false }
        }
        .accessibilityLabel(slice.title)
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }

    private func arrive() {
        withAnimation(animates ? .spring(response: 0.3, dampingFraction: 0.78).delay(delay) : nil) { hasArrived = true }
    }

    @ViewBuilder
    private var icon: some View {
        if case let .symbol(name) = slice.icon {
            Image(systemName: name)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(isHighlighted ? V6Palette.ink.opacity(0.85) : V6Palette.paper.opacity(0.88))
        } else {
            LaunchIconView(icon: slice.icon, size: 34)
        }
    }
}

struct RadialWedge: Shape {
    var angle: Double
    let width: Double

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // SwiftUI measures from three o'clock, slices from twelve.
        let start = Angle(radians: angle - width / 2 - .pi / 2), end = Angle(radians: angle + width / 2 - .pi / 2)
        var path = Path()
        path.addArc(center: center, radius: RadialLayout.deadZone, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: RadialLayout.diameter / 2 - 4, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}
