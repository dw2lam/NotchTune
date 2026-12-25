import AppKit
import SwiftUI

// MARK: - Layout tokens

/// The roomy Settings layout: one hero header per pane, then soft rounded
/// cards holding generously spaced rows. Every pane reads these numbers so
/// the rhythm stays identical from pane to pane.
enum SettingsMetrics {
    /// Widest the pane's column grows before it centers in a wide window.
    static let contentMaxWidth: CGFloat = 680
    static let paneHorizontalPadding: CGFloat = 32

    /// The pane column's width in a pane `paneWidth` wide: the same for
    /// every pane, scroll bar or not. A legacy (mouse) scroll bar lands on
    /// the column's own trailing padding, wider than the bar.
    static func columnWidth(forPaneWidth paneWidth: CGFloat) -> CGFloat {
        max(0, min(contentMaxWidth + paneHorizontalPadding * 2, paneWidth))
    }

    static func columnLeadingInset(forPaneWidth paneWidth: CGFloat) -> CGFloat {
        max(0, (paneWidth - columnWidth(forPaneWidth: paneWidth)) / 2)
    }
    static let paneTopPadding: CGFloat = 14
    static let paneBottomPadding: CGFloat = 44
    /// Space between the hero and the first card, and between cards.
    static let sectionSpacing: CGFloat = 30

    static let heroIconSize: CGFloat = 58

    static let cardCornerRadius: CGFloat = SettingsTheme.surfaceRadius
    static let cardHorizontalPadding: CGFloat = 20
    static let cardVerticalPadding: CGFloat = 4
    static let rowVerticalPadding: CGFloat = 14
    static let rowMinHeight: CGFloat = 54

    static let rowTitleFont = Font.system(size: 14)
    static let rowSubtitleFont = Font.system(size: 12)
    static let sectionTitleFont = Font.system(size: 15, weight: .semibold)
    static let footerFont = Font.system(size: 12)
}

// MARK: - On-screen gate

private struct SettingsWindowIsOnScreenKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False while the Settings window can't be seen — closed or hidden at
    /// launch, minimized, app hidden, on another Space or fully covered.
    /// Live previews stop their clocks then: SwiftUI keeps ticking
    /// `TimelineView`s and `.task` loops in a window nobody can see.
    var settingsWindowIsOnScreen: Bool {
        get { self[SettingsWindowIsOnScreenKey.self] }
        set { self[SettingsWindowIsOnScreenKey.self] = newValue }
    }
}

/// Sections a Settings link can land on: `.id`s inside a pane, posted as
/// `"<tab>#<anchor>"` with `.notchTuneSelectSettingsTab`.
enum SettingsAnchor {
    /// The music player card, on the Music page (once at the bottom of
    /// Sound: `"sound#music"` still lands there).
    static let music = "music"
    /// Arrange Tabs' order card (once Personalization's tabs card:
    /// `"appearance#tabs"` lands there too).
    static let notchTabs = "tabs"
    /// Arrange Tabs' layout tiles.
    static let tabLayout = "tab-layout"
    /// The Fan control section of the Vitals page (the old Fans tab).
    static let fanControl = "fans"
    /// The Vitals page's Figures card (value or percentage per widget).
    static let vitalsFigures = "vitals-figures"
    /// The Vitals page's layouts, and its widgets with their alerts.
    static let vitalsLook = "vitals-look"
    static let vitalsWidgets = "vitals-widgets"
    /// The Agents page's Meetings card.
    static let meetings = "meetings"
    /// Personalization's dial or plush card.
    static let levels = "levels"
    /// Appearance's Haptics card.
    static let haptics = "haptics"
    /// General's What's New card.
    static let whatsNew = "whats-new"
}

private struct SettingsScrollAnchorKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// The section (`SettingsAnchor`) the shown pane scrolls to as it opens.
    var settingsScrollAnchor: String? {
        get { self[SettingsScrollAnchorKey.self] }
        set { self[SettingsScrollAnchorKey.self] = newValue }
    }
}

extension View {
    /// Reports whether the hosting window is on screen (its occlusion state
    /// contains `.visible`) now and whenever that changes.
    func onWindowOnScreenChange(_ action: @escaping (Bool) -> Void) -> some View {
        background(WindowOnScreenReader(onChange: action))
    }
}

private struct WindowOnScreenReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) {
        view.stopObserving()
    }

    final class ReaderView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?
        private var lastReported: Bool?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            if let window {
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
            }
            report()
        }

        func stopObserving() {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            observer = nil
        }

        private func report() {
            // Harness: `NOTCHTUNE_HARNESS_SETTINGS_VISIBLE=1` treats the
            // parked window as seen, so live previews run and their cost
            // can be measured; parked below the desktop, its occlusion
            // otherwise depends on whatever is on the real screen.
            let forcedVisible = HarnessHeadless.isActive
                && ProcessInfo.processInfo.environment["NOTCHTUNE_HARNESS_SETTINGS_VISIBLE"] == "1"
            let isOnScreen = forcedVisible || (window?.occlusionState.contains(.visible) ?? false)
            guard isOnScreen != lastReported else { return }
            lastReported = isOnScreen
            // Never write SwiftUI state in the middle of a view update.
            let onChange = onChange
            DispatchQueue.main.async { onChange?(isOnScreen) }
        }
    }
}

// MARK: - Pane scaffold

/// A pane: hero header (notch glyph tile, title, one-line description) over
/// a scrolling column of cards.
struct SettingsPane<Hero: View, Content: View>: View {
    let title: String
    @ViewBuilder let hero: () -> Hero
    @ViewBuilder let content: () -> Content

    @Environment(\.settingsScrollAnchor) private var scrollAnchor

    var body: some View {
        // The column's place comes from the pane's OUTER width, never from
        // the scroll view's: with a mouse attached macOS shows legacy
        // scroll bars that take layout width, only on panes long enough to
        // scroll, so centring inside the scroll view shifted the column
        // sideways when switching between short and long panes.
        GeometryReader { outer in
            let column = SettingsMetrics.columnWidth(forPaneWidth: outer.size.width)
            let leading = SettingsMetrics.columnLeadingInset(forPaneWidth: outer.size.width)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                        hero()
                        content()
                        Color.clear.frame(height: 0).id(Self.bottomAnchor)
                    }
                    .padding(.horizontal, SettingsMetrics.paneHorizontalPadding)
                    .padding(.top, SettingsMetrics.paneTopPadding)
                    .padding(.bottom, SettingsMetrics.paneBottomPadding)
                    // Fixed width, leading-aligned: a row that overflows
                    // spills right instead of re-centring the whole column.
                    .frame(width: column, alignment: .leading)
                    .padding(.leading, leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear {
                // A link to a section of this pane (`SettingsAnchor`): once
                // laid out, bring it to the top.
                if let scrollAnchor {
                    DispatchQueue.main.async {
                        proxy.scrollTo(scrollAnchor, anchor: .top)
                    }
                }
                // Harness: `NOTCHTUNE_HARNESS_SETTINGS_SCROLL=bottom` captures
                // the end of a pane; any other value scrolls to the section
                // with that `.id` (e.g. `character`).
                guard let target = ProcessInfo.processInfo.environment["NOTCHTUNE_HARNESS_SETTINGS_SCROLL"] else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if target == "bottom" {
                        proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    } else {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
            .onChange(of: scrollAnchor) { _, anchor in
                guard let anchor else { return }
                withAnimation(.smooth(duration: 0.35)) {
                    proxy.scrollTo(anchor, anchor: .top)
                }
            }
            }
        }
        // Names the window (Window menu, VoiceOver) but never shows in the
        // title bar: the hero is the pane's title, and a small copy that
        // appeared there on scroll looked out of place.
        .navigationTitle(title)
        .modifier(HiddenToolbarTitle())
    }

    private static var bottomAnchor: String { "settings-pane-bottom" }
}

extension SettingsPane {
    /// A pane whose hero tile holds custom art (Personalization's character).
    init<Glyph: View>(
        title: String,
        subtitle: String,
        @ViewBuilder glyph: @escaping () -> Glyph,
        @ViewBuilder content: @escaping () -> Content
    ) where Hero == SettingsHeroHeader<SettingsHeroIcon<Glyph>> {
        self.title = title
        self.hero = {
            SettingsHeroHeader(title: title, subtitle: subtitle) {
                SettingsHeroIcon(glyph: glyph)
            }
        }
        self.content = content
    }

    /// The standard pane: the tab's own glyph in the hero.
    init(
        title: String,
        subtitle: String,
        systemImage: String,
        @ViewBuilder content: @escaping () -> Content
    ) where Hero == SettingsHeroHeader<SettingsHeroIcon<SettingsSymbolGlyph>> {
        self.init(title: title, subtitle: subtitle) {
            SettingsSymbolGlyph(systemName: systemImage, size: SettingsMetrics.heroIconSize)
        } content: {
            content()
        }
    }
}

private struct HiddenToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// The hero's large tile in the pane's colour, glowing beneath it.
struct SettingsHeroIcon<Glyph: View>: View {
    @ViewBuilder let glyph: () -> Glyph

    @Environment(\.settingsTint) private var tint

    var body: some View {
        SettingsGlyphTile(size: SettingsMetrics.heroIconSize, tint: tint, glyph: glyph)
            .shadow(color: tint.map { $0.bottom.opacity(0.5) } ?? SettingsTheme.paper.opacity(0.10), radius: 16, y: 6)
            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
    }
}

struct SettingsHeroHeader<Icon: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            icon()

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Cards

/// The card fill: frosted a shade lighter than the window's glass, with a
/// hairline rim that catches more light along the top — the island's rows,
/// scaled up.
struct SettingsCardBackground: View {
    var cornerRadius: CGFloat = SettingsMetrics.cardCornerRadius

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(SettingsTheme.surfaceFill)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [SettingsTheme.paper.opacity(0.17), SettingsTheme.surfaceStroke],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
    }
}

/// A titled group of rows. The heading sits above the card in calm semibold
/// type; an optional description sits under the heading, an optional footer
/// under the card. `accessory` goes trailing on the heading line.
struct SettingsCard<Accessory: View, Content: View>: View {
    var title: String? = nil
    var subtitle: String? = nil
    var footer: String? = nil
    var insets = EdgeInsets(
        top: SettingsMetrics.cardVerticalPadding,
        leading: SettingsMetrics.cardHorizontalPadding,
        bottom: SettingsMetrics.cardVerticalPadding,
        trailing: SettingsMetrics.cardHorizontalPadding
    )
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || subtitle != nil {
                HStack(alignment: .lastTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let title {
                            Text(title)
                                .font(SettingsMetrics.sectionTitleFont)
                                .foregroundStyle(SettingsTheme.paper.opacity(0.88))
                                .accessibilityAddTraits(.isHeader)
                        }
                        if let subtitle {
                            Text(subtitle)
                                .font(SettingsMetrics.rowSubtitleFont)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    accessory()
                }
                .padding(.horizontal, 4)
            }

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(insets)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SettingsCardBackground())

            if let footer {
                SettingsFooterText(footer)
            }
        }
    }
}

extension SettingsCard where Accessory == EmptyView {
    init(
        title: String? = nil,
        subtitle: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.footer = footer
        self.accessory = { EmptyView() }
        self.content = content
    }

    /// A card whose content runs edge to edge (a preview stage).
    init(
        title: String? = nil,
        subtitle: String? = nil,
        footer: String? = nil,
        insets: EdgeInsets,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.footer = footer
        self.insets = insets
        self.accessory = { EmptyView() }
        self.content = content
    }
}

/// Secondary explanatory text under a card.
struct SettingsFooterText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(SettingsMetrics.footerFont)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

/// Paper hairline between rows, inset to the card's content edge.
struct SettingsRowDivider: View {
    var leadingInset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(SettingsTheme.hairline)
            .frame(height: 1)
            .padding(.leading, leadingInset)
            .accessibilityHidden(true)
    }
}

// MARK: - Rows

/// Title over an optional secondary description.
struct SettingsRowLabel: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(SettingsMetrics.rowTitleFont)
                .foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(SettingsMetrics.rowSubtitleFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One roomy row: label on the leading side, control trailing.
struct SettingsRow<Label: View, Accessory: View>: View {
    var alignment: VerticalAlignment = .center
    @ViewBuilder let label: () -> Label
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: alignment, spacing: 16) {
            label()
            accessory()
                .fixedSize()
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }
}

extension SettingsRow where Label == SettingsRowLabel {
    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.label = { SettingsRowLabel(title: title, subtitle: subtitle) }
        self.accessory = accessory
    }
}

/// A switch row. The visible text is decorative; the switch itself carries
/// the title (and the description as its hint) for VoiceOver.
struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    init(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow {
            SettingsRowLabel(title: title, subtitle: subtitle)
                .accessibilityHidden(true)
                .contentShape(Rectangle())
                .onTapGesture { isOn.toggle() }
        } accessory: {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(SettingsSwitchToggleStyle())
                .accessibilityHint(subtitle ?? "")
        }
    }
}

enum SettingsPickerStyle {
    /// Trailing pop-up menu.
    case menu
    /// Trailing segmented control.
    case segmented
    /// Segmented control under the label — for a long description.
    case segmentedBelow
}

/// A row with a trailing menu or segmented picker, both in the island's
/// capsule style.
struct SettingsPickerRow<Value: Hashable>: View {
    let title: String
    var subtitle: String? = nil
    @Binding var selection: Value
    var style: SettingsPickerStyle = .menu
    let segments: [SettingsSegment<Value>]

    init(
        _ title: String,
        subtitle: String? = nil,
        selection: Binding<Value>,
        style: SettingsPickerStyle = .menu,
        segments: [SettingsSegment<Value>]
    ) {
        self.title = title
        self.subtitle = subtitle
        self._selection = selection
        self.style = style
        self.segments = segments
    }

    var body: some View {
        if style == .segmentedBelow {
            VStack(alignment: .leading, spacing: 12) {
                SettingsRowLabel(title: title, subtitle: subtitle)
                    .accessibilityHidden(true)
                picker
                    .accessibilityHint(subtitle ?? "")
            }
            .padding(.vertical, 16)
        } else {
            SettingsRow {
                SettingsRowLabel(title: title, subtitle: subtitle)
                    .accessibilityHidden(true)
            } accessory: {
                picker
                    .accessibilityHint(subtitle ?? "")
            }
        }
    }

    @ViewBuilder
    private var picker: some View {
        switch style {
        case .menu:
            SettingsMenuPicker(title, selection: $selection, segments: segments)
        case .segmented, .segmentedBelow:
            SettingsSegmentedControl(title: title, selection: $selection, segments: segments)
        }
    }
}

/// A row whose content sits UNDER the label (picture choices, previews).
struct SettingsStackedRow<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: () -> Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsRowLabel(title: title, subtitle: subtitle)
            content()
        }
        .padding(.vertical, 16)
    }
}

/// What few people need, behind one line at the end of a feature's options.
struct SettingsMoreRow<Content: View>: View {
    let title: String
    @Binding var isOpen: Bool
    @ViewBuilder let content: () -> Content

    init(_ title: String, isOpen: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        _isOpen = isOpen
        self.content = content
    }

    var body: some View {
        Button {
            withAnimation(.smooth(duration: 0.22)) { isOpen.toggle() }
        } label: {
            HStack(spacing: 8) {
                Text(title).font(SettingsMetrics.rowTitleFont)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? "Open" : "Closed")
        if isOpen { content() }
    }
}

/// A small status capsule in the island's bezel: a status-coloured glyph and
/// a short word.
struct SettingsStatusBadge: View {
    let text: String
    var systemImage: String = "checkmark.circle.fill"
    var color: Color = SettingsTheme.positive

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsTheme.paper.opacity(0.78))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(IslandGlassBezel(shape: Capsule(), tint: color))
        .accessibilityElement(children: .combine)
    }
}

/// A small round glyph button (play, reveal in Finder, copy) that lifts on
/// hover. `help` doubles as its accessibility label.
struct SettingsIconButton: View {
    let systemName: String
    let help: String
    var tint: Color? = nil
    var role: ButtonRole? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint ?? SettingsTheme.paper.opacity(0.72))
                .frame(width: 28, height: 28)
                .background(Circle().fill(SettingsTheme.paper.opacity(isHovered ? 0.13 : 0.07)))
                .overlay(Circle().strokeBorder(SettingsTheme.paper.opacity(0.1), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Picture tiles

/// What a tile's thumbnail sits on.
enum SettingsTileBackground {
    /// Black, like the island hardware itself — for glyphs drawn in the
    /// island's paper ink.
    case island
    /// The preview wallpaper, for miniature pills that sit on a desktop.
    case wallpaper
    /// A soft paper wash on the window, for app icons and display symbols.
    case neutral

    static let islandInk = Color(white: 0.04)
}

private struct SettingsTileHoveredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the pointer rests on the enclosing `SettingsTile`, so a
    /// thumbnail can wake up (the character sprites start running).
    var settingsTileIsHovered: Bool {
        get { self[SettingsTileHoveredKey.self] }
        set { self[SettingsTileHoveredKey.self] = newValue }
    }
}

/// A picture choice: a rounded thumbnail with an accent selection ring and a
/// check badge, a caption underneath. Hover lifts the ring, press squishes.
struct SettingsTile<Thumbnail: View>: View {
    let title: String
    var subtitle: String? = nil
    let isSelected: Bool
    var thumbnailHeight: CGFloat = 64
    var background: SettingsTileBackground = .island
    let action: () -> Void
    @ViewBuilder let thumbnail: () -> Thumbnail

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let thumbnailRadius: CGFloat = 11

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    backgroundView
                    thumbnail()
                        .environment(\.settingsTileIsHovered, isHovered)
                }
                .frame(maxWidth: .infinity)
                .frame(height: thumbnailHeight)
                .clipShape(RoundedRectangle(cornerRadius: thumbnailRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: thumbnailRadius, style: .continuous)
                        .strokeBorder(SettingsTheme.paper.opacity(0.1), lineWidth: 0.75)
                )
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .heavy))
                            .foregroundStyle(SettingsTheme.onAccent)
                            .frame(width: 17, height: 17)
                            .background(Circle().fill(SettingsTheme.accent))
                            .overlay(Circle().strokeBorder(SettingsTheme.ink.opacity(0.5), lineWidth: 1.5))
                            .padding(6)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    }
                }
                .padding(3.5)
                .overlay(
                    RoundedRectangle(cornerRadius: thumbnailRadius + 3.5, style: .continuous)
                        .strokeBorder(ringColor, lineWidth: isSelected ? 2.5 : 1.5)
                )

                VStack(spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsTileButtonStyle(reduceMotion: reduceMotion))
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isSelected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var ringColor: Color {
        if isSelected { return SettingsTheme.accent }
        return isHovered ? SettingsTheme.paper.opacity(0.2) : .clear
    }

    @ViewBuilder
    private var backgroundView: some View {
        switch background {
        case .island:
            SettingsTileBackground.islandInk
        case .wallpaper:
            PersonalizationWallpaper()
        case .neutral:
            Rectangle().fill(SettingsTheme.paper.opacity(0.05))
        }
    }
}

private struct SettingsTileButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A stacked row holding a title, an explanatory line and a row of tiles.
struct SettingsTileRow<Tiles: View>: View {
    let title: String
    var detail: String? = nil
    var spacing: CGFloat = 12
    /// Wraps the tiles into rows of this many (e.g. the ten characters);
    /// `nil` keeps them on one line.
    var columns: Int? = nil
    @ViewBuilder let tiles: () -> Tiles

    var body: some View {
        SettingsStackedRow(title, subtitle: detail) {
            if let columns {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columns),
                    alignment: .leading,
                    spacing: spacing
                ) {
                    tiles()
                }
            } else {
                HStack(alignment: .top, spacing: spacing) {
                    tiles()
                }
            }
        }
    }
}
