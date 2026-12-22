// Ported from Vorssaint (UI/Notch/NotchEqualizerBars.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

/// The bars under the Music tab's controls.
struct EqualizerSection: View {
    var module: EqualizerModule
    var isLive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 44

    var body: some View {
        ToolCard {
            content.frame(maxWidth: .infinity, minHeight: Self.height)
        }
        .onChange(of: isLive, initial: true) { _, live in
            // Access can change in System Settings while the notch is closed.
            if live { module.readAccess() }
        }
    }

    @ViewBuilder private var content: some View {
        switch module.display {
        case .hidden:
            EmptyView()
        case _ where reduceMotion:
            LyricsNote(symbol: "waveform", text: "The equalizer rests while Reduce Motion is on.")
        case .bars:
            EqualizerBars(module: module, isActive: isLive, count: module.options.barCount, color: module.barColor)
                .frame(height: Self.height)
                // Dimmed while there's nothing to hear.
                .opacity(module.isListening ? 1 : 0.4)
                .animation(.easeInOut(duration: 0.3), value: module.isListening)
                .accessibilityElement()
                .accessibilityLabel("Live equalizer")
        case .needsAccess:
            LyricsNote(
                symbol: "waveform", text: "To move with the music, the bars need System Audio access. Nothing is recorded.",
                action: "Allow…"
            ) { module.askForAccess() }
        case .denied:
            LyricsNote(symbol: "waveform.slash", text: "System Audio access is off for NotchTune.", action: "Open Settings") {
                module.openPermissionSettings()
            }
        case .silent:
            LyricsNote(
                symbol: "waveform.slash",
                text: "No sound from \(module.playerName) on this Mac. It may be playing on another device.",
                action: "Try Again"
            ) { module.tryAgain() }
        }
    }
}

extension EnvironmentValues {
    /// The equalizer, for the music pill's small bars (`closedBars`).
    @Entry var islandEqualizer: EqualizerModule?
}

/// Capsules drawn by Core Animation, moved by a display link that exists
/// only while they do.
struct EqualizerBars: NSViewRepresentable {
    var module: EqualizerModule
    var isActive: Bool
    var count: Int
    var color: NSColor
    /// Nil spreads the bars over the width.
    var barWidth: CGFloat?
    /// Still levels, for a picture.
    var pose: [Float]?

    func makeNSView(context: Context) -> EqualizerBarsView { EqualizerBarsView(module: module) }

    func updateNSView(_ view: EqualizerBarsView, context: Context) {
        view.configure(count: count, color: color, barWidth: barWidth, pose: pose)
        view.framesPerSecond = module.framesPerSecond
        view.sensitivity = module.options.sensitivity.gain
        view.isListening = module.isListening
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: EqualizerBarsView, coordinator: ()) { view.isActive = false }
}

final class EqualizerBarsView: NSView {
    private let module: EqualizerModule
    private var bars: [CALayer] = []
    private var barWidth: CGFloat?
    private var color = NSColor.white
    private var motion = EqualizerMotion(count: 1)
    private var reading: [Float] = []
    private var pose: [Float]?
    private var link: CADisplayLink?
    private var occlusion: (any NSObjectProtocol)?
    private var isReported = false
    private var lastFrame: CFTimeInterval = 0
    private var lastAnalyses: UInt64 = 0
    private var lastNews: CFTimeInterval = 0

    var sensitivity: Float = 1
    var framesPerSecond = EqualizerOptions.framesPerSecond {
        didSet { if framesPerSecond != oldValue { setFrameRate() } }
    }
    /// The notch is open on the bars (or the pill is playing).
    var isActive = false { didSet { if isActive != oldValue { visibilityChanged() } } }
    /// Levels are coming in.
    var isListening = false { didSet { if isListening != oldValue { updateLink() } } }

    init(module: EqualizerModule) {
        self.module = module
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var isMoving: Bool { link != nil }

    func configure(count: Int, color: NSColor, barWidth: CGFloat?, pose: [Float]?) {
        let count = max(1, count)
        guard count != bars.count || color != self.color || barWidth != self.barWidth || pose != self.pose else { return }
        self.color = color
        self.barWidth = barWidth
        self.pose = pose
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if bars.count != count {
            bars.forEach { $0.removeFromSuperlayer() }
            bars = (0..<count).map { _ in CALayer() }
            bars.forEach { layer?.addSublayer($0) }
            motion = EqualizerMotion(count: count)
        }
        for bar in bars { bar.backgroundColor = color.cgColor }
        place()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place()
        CATransaction.commit()
    }

    // MARK: Drawing

    /// Where the bars stand, for `count` in `width`.
    static func layout(count: Int, width: CGFloat, barWidth: CGFloat?) -> (bar: CGFloat, pitch: CGFloat, start: CGFloat) {
        if let barWidth {
            let pitch = count > 1 ? min(barWidth + 2, (width - barWidth) / CGFloat(count - 1)) : 0
            let used = pitch * CGFloat(count - 1) + barWidth
            return (barWidth, pitch, (width - used) / 2 + barWidth / 2)
        }
        let pitch = width / CGFloat(count), bar = min(8, max(2, (pitch * 0.46).rounded(.down)))
        return (bar, pitch, pitch / 2)
    }

    static func height(level: Float, in height: CGFloat, barWidth: CGFloat) -> CGFloat {
        barWidth + max(0, height - barWidth) * CGFloat(min(1, max(0, level)))
    }

    private func place() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let layout = Self.layout(count: bars.count, width: bounds.width, barWidth: barWidth)
        for (index, bar) in bars.enumerated() {
            bar.cornerRadius = layout.bar / 2
            bar.position = CGPoint(x: layout.start + CGFloat(index) * layout.pitch, y: bounds.midY)
            bar.bounds = CGRect(x: 0, y: 0, width: layout.bar, height: Self.height(level: level(index), in: bounds.height, barWidth: layout.bar))
        }
    }

    private func level(_ index: Int) -> Float {
        guard let pose else { return motion.levels[index] }
        return pose.indices.contains(index) ? pose[index] : 0
    }

    // MARK: Visibility

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = window.map { window in
            NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibilityChanged() }
            }
        }
        visibilityChanged()
    }

    override func viewDidHide() { super.viewDidHide(); visibilityChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); visibilityChanged() }

    private var isOnScreen: Bool {
        isActive && !isHiddenOrHasHiddenAncestor && window?.occlusionState.contains(.visible) == true
    }

    /// Told to the module a moment later: this can run inside a SwiftUI
    /// update, which mustn't change what it reads.
    private func visibilityChanged() {
        updateLink()
        guard isOnScreen != isReported else { return }
        Task { @MainActor [self] in
            guard isOnScreen != isReported else { return }
            isReported.toggle()
            module.setShowing(ObjectIdentifier(self), isReported)
        }
    }

    // MARK: Frames

    private func updateLink() {
        guard isOnScreen, isListening || !motion.isAtRest else {
            link?.invalidate()
            link = nil
            return
        }
        guard link == nil else { return }
        let link = displayLink(target: EqualizerFrames(self), selector: #selector(EqualizerFrames.frame(_:)))
        self.link = link
        lastFrame = 0
        setFrameRate()
        link.add(to: .main, forMode: .common)
    }

    private func setFrameRate() {
        let rate = Float(framesPerSecond)
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
    }

    /// One frame: the latest levels onto the layers.
    func step(at time: CFTimeInterval) {
        let elapsed = lastFrame > 0 ? time - lastFrame : 1.0 / 30
        lastFrame = time
        if reading.count != module.bandCount { reading = [Float](repeating: 0, count: module.bandCount) }
        let analyses = module.read(into: &reading)
        if analyses != lastAnalyses {
            lastAnalyses = analyses
            lastNews = time
        }
        // The tap sleeps when the player does: let the bars fall.
        let isFresh = analyses > 0 && time - lastNews < 0.2
        let wasAtRest = motion.isAtRest
        reading.withUnsafeBufferPointer { levels in
            motion.advance(isFresh ? levels : UnsafeBufferPointer(start: nil, count: 0), sensitivity: sensitivity, frames: Float(elapsed * 30))
        }
        if wasAtRest, motion.isAtRest {
            if !isListening { updateLink() }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let width = bar.bounds.width
            bar.bounds.size.height = Self.height(level: motion.levels[index], in: bounds.height, barWidth: width)
        }
        CATransaction.commit()
    }
}

/// A display link keeps its target alive; the view must not be it.
private final class EqualizerFrames: NSObject {
    private weak var view: EqualizerBarsView?
    init(_ view: EqualizerBarsView) { self.view = view }

    @MainActor @objc func frame(_ link: CADisplayLink) {
        guard let view else { return link.invalidate() }
        view.step(at: link.timestamp)
    }
}

// MARK: - Settings

struct EqualizerSettings: View {
    @Bindable var module: EqualizerModule

    var body: some View {
        switch module.access {
        case .notAsked, .denied:
            let isDenied = module.access == .denied
            SettingsRow(
                "System Audio access",
                subtitle: isDenied ? "Off in System Settings. The bars can’t hear the music without it." : "macOS asks once. The bars can’t hear the music without it."
            ) {
                Button(isDenied ? "Open Settings" : "Allow…") {
                    isDenied ? module.openPermissionSettings() : module.askForAccess()
                }
            }
            SettingsRowDivider()
        default:
            EmptyView()
        }
        SettingsPickerRow(
            "Bars", selection: $module.options.barCount, style: .segmented,
            segments: EqualizerOptions.barCounts.map { SettingsSegment($0, "\($0)") }
        )
        SettingsRowDivider()
        SettingsPickerRow(
            "Sensitivity", selection: $module.options.sensitivity, style: .segmented,
            segments: EqualizerSensitivity.allCases.map { SettingsSegment($0, $0.title) }
        )
        SettingsRowDivider()
        SettingsPickerRow(
            "Color", subtitle: "From the album cover, or your Mac’s accent color.", selection: $module.options.tint, style: .segmented,
            segments: EqualizerTint.allCases.map { SettingsSegment($0, $0.title) }
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Slow down on battery", subtitle: "Draws half as often on battery power and in Low Power Mode.",
            isOn: $module.options.savesBattery
        )
        if module.offersClosedBars {
            SettingsRowDivider()
            SettingsToggleRow(
                "Closed notch", subtitle: "The small music bars move with the sound too.",
                isOn: $module.options.usesClosedNotch
            )
        }
        SettingsFooterText("Listens only to your music player, only while it plays and the bars are on screen. Nothing is recorded or sent.")
            .padding(.vertical, 8)
            .task { module.readAccess() }
    }
}
