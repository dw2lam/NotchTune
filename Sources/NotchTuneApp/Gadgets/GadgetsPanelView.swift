import AVFoundation
import NotchTuneHighStereo
import SwiftUI

struct GadgetsContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The Gadgets tab: AirPods up top (a 3D model, battery, noise control and
/// Spatial Audio), Better mic audio under them, then the other connected
/// Bluetooth devices with their batteries. Reads run only while this view is
/// on screen in the open notch.
struct GadgetsPanelView: View {
    var feature: GadgetsFeature
    /// The notch is open on this tab; the monitor runs only then.
    var isLive: Bool
    var horizontalPadding: CGFloat = 16
    var lang: LanguageManager = .shared
    /// Renders: a still of the 3D model in place of the live SceneKit view.
    var modelSnapshot: NSImage?

    @State private var monitorOwner = UUID()
    @State private var sceneHolder = AirPodsSceneHolder()
    @State private var showsNotConnected = false

    private var monitor: GadgetsMonitor { feature.monitor }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let airPods = monitor.airPods {
                AirPodsCard(
                    airPods: airPods,
                    feature: feature,
                    sceneHolder: sceneHolder,
                    isLive: isLive,
                    lang: lang,
                    modelSnapshot: modelSnapshot,
                    onSelectMode: { monitor.setListeningMode($0) }
                )
                if feature.showsMicAudio(for: airPods) {
                    MicAudioCard(controller: feature.highStereo, lang: lang)
                }
            }

            if !monitor.devices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    GadgetsSectionHeader(title: lang.t("island.gadgets.section.devices"))
                    devicesCard
                }
            } else if monitor.airPods == nil, monitor.hasLoaded {
                emptyState
            }

            if !monitor.notConnected.isEmpty {
                notConnectedLine
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 2)
        .padding(.bottom, 14)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: GadgetsContentHeightKey.self, value: geometry.size.height)
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: monitor.airPods?.id)
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: monitor.devices.map(\.id))
        .task(id: isLive) {
            if isLive {
                monitor.start(owner: monitorOwner)
                // One CoreAudio scan off the main thread, for Better mic audio's state line.
                feature.highStereo.refreshDevices()
            } else {
                monitor.stop(owner: monitorOwner)
            }
        }
        .onDisappear {
            monitor.stop(owner: monitorOwner)
        }
    }

    // MARK: Devices

    private var devicesCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(monitor.devices.enumerated()), id: \.element.id) { index, device in
                if index > 0 {
                    Rectangle()
                        .fill(.white.opacity(0.06))
                        .frame(height: 0.5)
                        .padding(.leading, 44)
                }
                GadgetDeviceRow(device: device, lang: lang)
            }
        }
        .padding(.vertical, 4)
        .gadgetsCard()
    }

    private var notConnectedLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { showsNotConnected.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Text(lang.t("island.gadgets.notConnected", monitor.notConnected.count))
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(showsNotConnected ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white.opacity(0.4))
                .contentShape(Rectangle())
            }
            .buttonStyle(NotchPlainButtonStyle())
            if showsNotConnected {
                Text(monitor.notConnected.joined(separator: " · "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.32))
                    .lineLimit(2)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 7) {
            Image(systemName: "airpodspro")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.white.opacity(0.32))
            Text(lang.t("island.gadgets.empty.title"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
            Text(lang.t("island.gadgets.empty.subtitle"))
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.4))
                .multilineTextAlignment(.center)
            Button(lang.t("island.gadgets.openBluetooth")) {
                GadgetsFeature.openBluetoothSettings()
            }
            .buttonStyle(GadgetsCapsuleButtonStyle())
            .padding(.top, 3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .gadgetsCard()
    }
}

// MARK: - AirPods card

private struct AirPodsCard: View {
    let airPods: AirPodsStatus
    var feature: GadgetsFeature
    let sceneHolder: AirPodsSceneHolder
    var isLive: Bool
    var lang: LanguageManager
    var modelSnapshot: NSImage?
    var onSelectMode: (ListeningMode) -> Void

    private var tracker: HeadTracker? {
        // Not made until the card shows, and never in renders.
        modelSnapshot == nil ? feature.headTracker : nil
    }

    private var followsHead: Bool {
        feature.followHead && (tracker?.isRunning ?? false)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            AirPodsArtwork(
                airPods: airPods,
                holder: sceneHolder,
                isLive: isLive,
                followsHead: followsHead,
                snapshot: modelSnapshot
            )
            .frame(width: 212, height: 178)
            .overlay(alignment: .bottomLeading) { followHeadButton }

            VStack(alignment: .leading, spacing: 11) {
                header
                batteries
                if !airPods.supportedModes.isEmpty {
                    noiseControl
                }
            }
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 4)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .gadgetsCard()
        .task(id: TrackingKey(isLive: isLive, follow: feature.followHead, hasModel: sceneHolder.scene(for: airPods.productID) != nil)) {
            // Only a 3D model follows the head; glyphs never ask for Motion access.
            guard let tracker, sceneHolder.scene(for: airPods.productID) != nil else { return }
            tracker.onAttitude = { [weak scene = sceneHolder.scene(for: airPods.productID)] attitude in
                scene?.follow(attitude: attitude)
            }
            if isLive && feature.followHead {
                tracker.start()
            } else {
                tracker.stop()
            }
        }
        .onDisappear { tracker?.stop() }
    }

    private struct TrackingKey: Equatable {
        var isLive: Bool
        var follow: Bool
        /// The model loads after the card appears.
        var hasModel: Bool
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(airPods.name)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if let spatial = airPods.spatialMode {
                spatialBadge(spatial)
            }
        }
    }

    /// Spatial Audio, read-only: macOS doesn't let other apps switch it, so
    /// the badge says what it is and opens Bluetooth settings.
    private func spatialBadge(_ mode: SpatialAudioMode) -> some View {
        Button {
            GadgetsFeature.openBluetoothSettings()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 9, weight: .semibold))
                Text(lang.t(mode.titleKey))
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.55))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(.white.opacity(0.07)))
        }
        .buttonStyle(NotchPlainButtonStyle())
        .help(lang.t("island.gadgets.spatial.help"))
        .accessibilityLabel(lang.t("island.gadgets.spatial.accessibility", lang.t(mode.titleKey)))
    }

    // MARK: Batteries

    private var batteries: some View {
        HStack(spacing: 14) {
            if airPods.isMultiBattery {
                BatteryRing(battery: airPods.left, glyph: "airpodpro.left", label: lang.t("island.gadgets.left"), dimmed: airPods.leftInEar == false)
                BatteryRing(battery: airPods.right, glyph: "airpodpro.right", label: lang.t("island.gadgets.right"), dimmed: airPods.rightInEar == false)
                BatteryRing(battery: airPods.caseBattery, glyph: "airpodspro.chargingcase.wireless.fill", label: lang.t("island.gadgets.case"))
            } else {
                BatteryRing(battery: airPods.single, glyph: "airpodspro", label: lang.t("island.gadgets.battery"))
            }
        }
    }

    // MARK: Noise control

    private var noiseControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(lang.t("island.gadgets.noiseControl"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
            HStack(spacing: 6) {
                ForEach(airPods.supportedModes) { mode in
                    ModeButton(
                        systemImage: mode.systemImage,
                        title: lang.t(mode.titleKey),
                        isSelected: airPods.listeningMode == mode,
                        isEnabled: airPods.canSetListeningMode
                    ) {
                        onSelectMode(mode)
                    }
                }
            }
        }
    }

    // MARK: Follow head

    @ViewBuilder
    private var followHeadButton: some View {
        // Head tracking moves the 3D model; the glyphs have nothing to turn.
        if let tracker, tracker.access != .unavailable, sceneHolder.scene(for: airPods.productID) != nil {
            let on = feature.followHead
            let denied = tracker.access == .denied
            // A labelled pill, not a bare icon: what it does is written on it.
            // On, it fills white; while following, a tap re-centres the model
            // on where you're looking, and the × turns it off.
            HStack(spacing: 0) {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        if on, tracker.isRunning { tracker.recenter() } else { feature.followHead = true }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: denied ? "exclamationmark.triangle.fill" : "person.and.background.dotted")
                            .font(.system(size: 10, weight: .semibold))
                        Text(lang.t(on && tracker.isRunning ? "island.gadgets.followHead.recenter" : "island.gadgets.followHead"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.leading, 9)
                    .padding(.trailing, on ? 4 : 10)
                    .frame(height: 24)
                    .contentShape(Capsule())
                }
                .buttonStyle(NotchPlainButtonStyle())
                .help(lang.t(denied ? "island.gadgets.followHead.denied" : "island.gadgets.followHead.help"))
                if on {
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { feature.followHead = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .frame(width: 20, height: 24)
                            .padding(.trailing, 3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchPlainButtonStyle())
                    .accessibilityLabel(lang.t("island.gadgets.followHead.stop"))
                }
            }
            .foregroundStyle(on ? Color.black : Color.white.opacity(0.85))
            .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.12)))
            .padding(8)
            .help(lang.t(tracker.access == .denied ? "island.gadgets.followHead.denied" : "island.gadgets.followHead.help"))
            .accessibilityLabel(lang.t("island.gadgets.followHead"))
            .accessibilityValue(on ? lang.t("island.gadgets.on") : lang.t("island.gadgets.off"))
        }
    }
}

// MARK: - Better mic audio

private struct MicAudioCard: View {
    var controller: HighStereoController
    var lang: LanguageManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                GadgetsGlyph(systemImage: "waveform.badge.mic", tint: controller.isEnabled ? .white : .white.opacity(0.75))
                VStack(alignment: .leading, spacing: 1) {
                    Text(lang.t("island.gadgets.mic.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Text(stateText)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(stateTint)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 6)
                if controller.isEnabled {
                    instantMicChip
                }
                Toggle(lang.t("island.gadgets.mic.title"), isOn: Binding(get: { controller.isEnabled }, set: { controller.isEnabled = $0 }))
                    .toggleStyle(GadgetsSwitchStyle())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .gadgetsCard()
        .animation(.spring(response: 0.35, dampingFraction: 0.88), value: controller.isEnabled)
        .animation(.easeInOut(duration: 0.2), value: controller.state)
    }

    /// Instant Mic, as a chip beside the switch while Better mic audio is on.
    private var instantMicChip: some View {
        let on = controller.prewarmMic
        let denied = controller.micAuthStatus == .denied || controller.micAuthStatus == .restricted
        return Button {
            controller.prewarmMic.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: denied && on ? "mic.slash.fill" : "bolt.fill")
                    .font(.system(size: 8.5, weight: .bold))
                Text(lang.t("island.gadgets.mic.instant"))
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(on ? Color.black : Color.white.opacity(0.7))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(on ? Color.white.opacity(0.92) : Color.white.opacity(0.09)))
        }
        .buttonStyle(NotchPlainButtonStyle())
        .help(lang.t(denied ? "island.gadgets.mic.instant.denied" : "island.gadgets.mic.instant.help"))
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    private var stateText: String {
        switch controller.state {
        case .off:
            return lang.t("island.gadgets.mic.state.off")
        case .noSupportedDevice:
            // The card only shows for supported AirPods; before the first
            // CoreAudio scan lands, or while their audio device comes up.
            return lang.t(controller.isEnabled ? "island.gadgets.mic.state.waiting" : "island.gadgets.mic.state.off")
        case .enabling: return lang.t("island.gadgets.mic.state.switching")
        case .disabling: return lang.t("island.gadgets.mic.state.turningOff")
        case .activeHighStereo: return lang.t("island.gadgets.mic.state.high")
        case .activeLowOrDegraded(let rate):
            return rate > 0 && rate <= 16_000
                ? lang.t("island.gadgets.mic.state.mono")
                : lang.t("island.gadgets.mic.state.low", Self.rate(rate))
        case .pendingMicReset: return lang.t("island.gadgets.mic.state.waitMic")
        case .pendingAudioPause: return lang.t("island.gadgets.mic.state.waitPause")
        case .paused(let reason):
            switch reason {
            case .sleep: return lang.t("island.gadgets.mic.state.pausedSleep")
            case .locked: return lang.t("island.gadgets.mic.state.pausedLocked")
            case .idle: return lang.t("island.gadgets.mic.state.pausedIdle")
            }
        }
    }

    private var stateTint: Color {
        switch controller.state {
        case .activeHighStereo: Color(red: 0.36, green: 0.86, blue: 0.48)
        case .activeLowOrDegraded: Color(red: 1.0, green: 0.74, blue: 0.3)
        default: .white.opacity(0.45)
        }
    }

    static func rate(_ hz: Double) -> String {
        guard hz > 0 else { return "—" }
        let khz = hz / 1000
        return abs(khz.rounded() - khz) < 0.05 ? String(format: "%.0f kHz", khz) : String(format: "%.1f kHz", khz)
    }
}

// MARK: - Pieces

/// The battery ring from iOS's Batteries widget: the device's glyph inside,
/// the percentage under it. Green while charging, red at 20 % or less.
struct BatteryRing: View {
    let battery: GadgetBattery?
    let glyph: String
    let label: String
    var dimmed = false
    var size: CGFloat = 42

    private var fraction: Double { Double(battery?.percent ?? 0) / 100 }

    private var tint: Color {
        guard let battery else { return .white.opacity(0.2) }
        if battery.isCharging { return Color(red: 0.2, green: 0.84, blue: 0.4) }
        if battery.isLow { return Color(red: 1.0, green: 0.27, blue: 0.23) }
        return .white.opacity(0.92)
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.1), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.spring(response: 0.6, dampingFraction: 0.9), value: fraction)
                Image(systemName: glyph)
                    .font(.system(size: size * 0.36, weight: .regular))
                    .foregroundStyle(.white.opacity(dimmed ? 0.4 : 0.88))
                if battery?.isCharging == true {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7.5, weight: .heavy))
                        .foregroundStyle(.black)
                        .frame(width: 13, height: 13)
                        .background(Circle().fill(tint))
                        .offset(x: size * 0.36, y: -size * 0.36)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: size, height: size)
            Text(battery.map { "\($0.percent)%" } ?? "—")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(battery == nil ? 0.35 : 0.86))
                .contentTransition(.numericText())
        }
        .opacity(dimmed ? 0.7 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(battery.map { "\($0.percent)%\($0.isCharging ? ", charging" : "")" } ?? "—")
    }
}

/// One noise-control option, Control Center style: a round button with the
/// mode's glyph, its name under it, filled when it's on.
private struct ModeButton: View {
    let systemImage: String
    let title: String
    let isSelected: Bool
    let isEnabled: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.78))
                    .frame(width: 30, height: 30)
                    .background(
                        Circle().fill(isSelected ? Self.accent : Color.white.opacity(hovered ? 0.16 : 0.1))
                    )
                    .shadow(color: isSelected ? Self.accent.opacity(0.45) : .clear, radius: 6, y: 1)
                Text(title)
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.white.opacity(isSelected ? 0.9 : 0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .disabled(!isEnabled)
        .onHover { hovered = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isSelected)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Control Center's blue.
    static let accent = Color(red: 0.04, green: 0.52, blue: 1.0)
}

private struct GadgetDeviceRow: View {
    let device: GadgetDevice
    var lang: LanguageManager

    var body: some View {
        HStack(spacing: 10) {
            GadgetsGlyph(systemImage: device.kind.systemImage)
            Text(device.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if let battery = device.battery {
                Text("\(battery.percent)%")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.72))
                    .contentTransition(.numericText())
                BatteryCapsule(battery: battery)
            } else {
                Text(lang.t("island.gadgets.connected"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// A small horizontal battery, like the one in the menu bar.
struct BatteryCapsule: View {
    let battery: GadgetBattery

    private var tint: Color {
        if battery.isCharging { return Color(red: 0.2, green: 0.84, blue: 0.4) }
        if battery.isLow { return Color(red: 1.0, green: 0.27, blue: 0.23) }
        return .white.opacity(0.88)
    }

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.2, style: .continuous)
                    .stroke(.white.opacity(0.35), lineWidth: 1)
                GeometryReader { geometry in
                    RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                        .fill(tint)
                        .frame(width: max(2, (geometry.size.width) * CGFloat(battery.percent) / 100))
                }
                .padding(1.8)
                if battery.isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7, weight: .heavy))
                        .foregroundStyle(.black.opacity(0.85))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: 23, height: 11.5)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(.white.opacity(0.35))
                .frame(width: 1.6, height: 4)
        }
        .accessibilityHidden(true)
    }
}

/// A device glyph in a soft circle.
struct GadgetsGlyph: View {
    let systemImage: String
    var tint: Color = .white.opacity(0.8)

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 26, height: 26)
            .background(Circle().fill(.white.opacity(0.08)))
    }
}

/// A section header like iOS's grouped lists: small SF Pro caps in a
/// secondary colour, set in from the card's edge.
struct GadgetsSectionHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(.white.opacity(0.45))
            .padding(.leading, 10)
            .padding(.top, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A small switch drawn in SwiftUI (the AppKit one goes grey in the
/// non-key notch panel): Control Center blue with a white knob when on.
private struct GadgetsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        GadgetsSwitch(configuration: configuration)
    }
}

private struct GadgetsSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isOn = configuration.isOn
        Capsule()
            .fill(isOn ? ModeButton.accent : Color.white.opacity(0.16))
            .frame(width: 32, height: 19)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .frame(width: 15, height: 15)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                    .padding(2)
            }
            .contentShape(Capsule())
            .onTapGesture {
                withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.78)) {
                    configuration.isOn.toggle()
                }
            }
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .toggleStyle(.switch)
            }
    }
}

private struct GadgetsCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(.white.opacity(configuration.isPressed ? 0.18 : 0.1)))
    }
}

extension View {
    /// The Vitals tab's card: a faint fill and a hairline edge.
    func gadgetsCard() -> some View {
        background(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .fill(.white.opacity(0.035))
                .overlay(
                    RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 0.5)
                )
        )
    }
}
