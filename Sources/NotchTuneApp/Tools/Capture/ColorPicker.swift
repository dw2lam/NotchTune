// Ported from Vorssaint (Core/ColorValue.swift, Services/QuickTools/ColorSamplerService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

/// An sRGB color, 0…255 a channel.
struct PickedColor: Equatable, Hashable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    /// Channels 0…1. A wide color picked on a P3 display can fall outside.
    init(red: Double, green: Double, blue: Double) {
        func byte(_ value: Double) -> UInt8 { value.isFinite ? UInt8((min(max(value, 0), 1) * 255).rounded()) : 0 }
        self.red = byte(red)
        self.green = byte(green)
        self.blue = byte(blue)
    }

    init?(hex: String) {
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        red = UInt8(value >> 16 & 255)
        green = UInt8(value >> 8 & 255)
        blue = UInt8(value & 255)
    }

    init?(_ color: NSColor) {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        self.init(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
    }

    var hex: String { String(format: "%02X%02X%02X", Int(red), Int(green), Int(blue)) }

    var color: Color { Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255) }

    /// Hue in degrees, the others 0…1.
    var hsl: (hue: Double, saturation: Double, lightness: Double) {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let high = max(r, g, b), low = min(r, g, b), range = high - low
        let lightness = (high + low) / 2
        guard range > 0 else { return (0, 0, lightness) }
        let sector = high == r ? (g - b) / range : high == g ? (b - r) / range + 2 : (r - g) / range + 4
        let hue = (sector * 60 + 360).truncatingRemainder(dividingBy: 360)
        return (hue, range / (1 - abs(2 * lightness - 1)), lightness)
    }

    enum Format: String, CaseIterable, Sendable {
        case hex, bareHex, rgb, hsl, swiftUI, nsColor

        var title: String {
            switch self {
            case .hex: "Hex"
            case .bareHex: "Hex without #"
            case .rgb: "RGB"
            case .hsl: "HSL"
            case .swiftUI: "SwiftUI"
            case .nsColor: "NSColor"
            }
        }
    }

    func text(_ format: Format) -> String {
        // Code, not prose: always a decimal point, whatever the region.
        let posix = Locale(identifier: "en_US_POSIX")
        func code(_ pattern: String) -> String {
            String(format: pattern, locale: posix, Double(red) / 255, Double(green) / 255, Double(blue) / 255)
        }
        switch format {
        case .hex: return "#\(hex)"
        case .bareHex: return hex
        case .rgb: return "rgb(\(red), \(green), \(blue))"
        case .hsl:
            let (hue, saturation, lightness) = hsl
            return "hsl(\(Int(hue.rounded()) % 360), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%)"
        case .swiftUI: return code("Color(red: %.3f, green: %.3f, blue: %.3f)")
        case .nsColor: return code("NSColor(srgbRed: %.3f, green: %.3f, blue: %.3f, alpha: 1)")
        }
    }
}

/// Copies any color on screen with macOS's own loupe, which needs no
/// permission. On but idle it holds one shortcut.
@MainActor
@Observable
final class ColorPickerModule: ToolModule {
    static let maxRecent = 12
    static let actions: [(id: String, title: String)] = [("pick", "Shortcut")]

    let id = ToolFeatureID.colorPicker
    @ObservationIgnored let context: ToolContext
    @ObservationIgnored private let outlet: CaptureOutlet
    @ObservationIgnored private let shortcuts: ToolShortcutCenter
    @ObservationIgnored private let sample: @MainActor (@escaping @MainActor (NSColor?) -> Void) -> Void
    private var storedFormat: PickedColor.Format?
    private var storedRecent: [PickedColor]?
    private(set) var isPicking = false
    /// Shows a tick on the color just copied.
    private(set) var copied: PickedColor?

    init(
        context: ToolContext, outlet: CaptureOutlet = .live, shortcuts: ToolShortcutCenter = .shared,
        sample: @escaping @MainActor (@escaping @MainActor (NSColor?) -> Void) -> Void = ColorPickerModule.systemLoupe
    ) {
        self.context = context
        self.outlet = outlet
        self.shortcuts = shortcuts
        self.sample = sample
    }

    static func systemLoupe(_ done: @escaping @MainActor (NSColor?) -> Void) {
        let sampler = NSColorSampler()
        Task { @MainActor in
            // Held here until the loupe is gone; it closes with its owner.
            let color = await sampler.sample()
            done(color)
        }
    }

    private var saved: CaptureDefaults { CaptureDefaults(defaults: context.defaults, feature: id) }

    var format: PickedColor.Format {
        get { storedFormat ?? saved.choice("format", .hex) }
        set {
            storedFormat = newValue
            saved.set("format", newValue.rawValue)
        }
    }

    private(set) var recent: [PickedColor] {
        get { storedRecent ?? Array(saved.texts("recent").compactMap(PickedColor.init(hex:)).prefix(Self.maxRecent)) }
        set {
            storedRecent = newValue
            saved.set("recent", newValue.map(\.hex))
        }
    }

    func start() { registerShortcuts() }

    func stop() {
        shortcuts.removeAll(for: id)
        copied = nil
        storedFormat = nil
        storedRecent = nil
    }

    func registerShortcuts() {
        shortcuts.set("\(id.rawValue).pick", ToolShortcutCenter.saved(id, "pick", in: context.defaults)) { [weak self] in
            self?.context.closeNotch()
            self?.pick()
        }
    }

    var tiles: [ToolTile] {
        [ToolTile(id: "color.pick", feature: id, title: "Pick Color", symbol: "eyedropper") { [weak self] in self?.pick() }]
    }

    func notchSection(isLive: Bool) -> AnyView? {
        recent.isEmpty ? nil : AnyView(ToolCard("Recent Colors", symbol: "eyedropper") {
            ColorStrip(module: self)
        })
    }

    var settingsView: AnyView? { AnyView(ColorPickerSettings(module: self)) }

    func pick() {
        guard !isPicking else { return }
        isPicking = true
        sample { [weak self] color in
            guard let self else { return }
            isPicking = false
            guard let color, let picked = PickedColor(color), context.store.isEnabled(id) else { return }
            recent = Array(([picked] + recent.filter { $0 != picked }).prefix(Self.maxRecent))
            copy(picked)
            context.notice("Copied \(picked.text(format))")
        }
    }

    func copy(_ color: PickedColor, as format: PickedColor.Format? = nil) {
        outlet.copyText(color.text(format ?? self.format))
        copied = color
    }

    func clearRecent() {
        recent = []
        copied = nil
    }
}

struct ColorStrip: View {
    let module: ColorPickerModule

    var body: some View {
        HStack(spacing: 7) {
            ForEach(module.recent, id: \.self) { color in
                Button { module.copy(color) } label: {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(color.color)
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(V6Palette.paper.opacity(0.22), lineWidth: 0.75))
                        .overlay {
                            if module.copied == color {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(color.hsl.lightness > 0.6 ? .black : .white)
                            }
                        }
                        .frame(maxWidth: 32)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NotchPlainButtonStyle())
                .help("Copy \(color.text(module.format))")
                .accessibilityLabel("Copy \(color.text(module.format))")
                .contextMenu {
                    ForEach(PickedColor.Format.allCases, id: \.self) { format in
                        Button(color.text(format)) { module.copy(color, as: format) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct ColorPickerSettings: View {
    @Bindable var module: ColorPickerModule

    var body: some View {
        CaptureShortcutRows(feature: .colorPicker, actions: ColorPickerModule.actions, defaults: module.context.defaults, onChange: module.registerShortcuts)
        SettingsRowDivider()
        SettingsPickerRow("Copy as", subtitle: (module.recent.first ?? PickedColor(red: 0.2, green: 0.55, blue: 0.95)).text(module.format), selection: $module.format, segments: PickedColor.Format.allCases.map {
            SettingsSegment($0, $0.title)
        })
        if !module.recent.isEmpty {
            SettingsRowDivider()
            SettingsStackedRow("Recent colors", subtitle: "Click one to copy it again.") {
                HStack {
                    ColorStrip(module: module)
                    Button("Clear", action: module.clearRecent)
                        .accessibilityLabel("Clear recent colors")
                }
            }
        }
    }
}
