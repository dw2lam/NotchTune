import AppKit
import SwiftUI

/// Brings things out of the notch for a moment: the level a key is changing,
/// what just finished, and what the Mac has to say. The closed notch grows
/// into them, around its cutout; under the open one they hang from its edge.
/// They share a window of their own, just under the notch's, so a full-screen
/// app, which hides the notch, still gets the level.
@MainActor
final class NotchDropPresenter {
    /// What a drop window shows.
    @MainActor
    @Observable
    final class Contents {
        fileprivate(set) var showsLevel = false
        fileprivate(set) var peek: FinishedPeek?
        fileprivate(set) var showsAlert = false

        /// For pictures and tests.
        func preview(level: Bool, peek: FinishedPeek?, alert: Bool = false) { (showsLevel, self.peek, showsAlert) = (level, peek, alert) }
    }

    /// What can be clicked.
    private enum Row { case peek, alert }

    private struct Drop {
        let panel: WindowPanel
        let screen: NSScreen
    }

    private weak var model: AppModel?
    private let contents = Contents()
    /// A level for a display the notch isn't on.
    private let otherContents = Contents()
    private var main: Drop?
    private var other: Drop?
    /// Over those rows alone: the drop itself lets every click through.
    private var buttons: [Row: WindowPanel] = [:]
    private var buttonPeek: FinishedPeek?
    /// Over the level, for a hand to move it.
    private var handle: WindowPanel?
    private var track: LevelTrack?
    private var peekStart: Task<Void, Never>?
    private var cleanUp: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        let gauge = model.tools.context.gauge
        gauge.onPresent = { [weak self] in self?.present($0) }
        gauge.onDismiss = { [weak self] in self?.levelIsGone() }
        gauge.onTurnout = { [weak self] in self?.placeHandle() }
        model.onFinishedPeekChange = { [weak self] in self?.peekChanged() }
        let alerts = model.tools.context.alerts
        alerts.canShow = { [weak self] in self?.canShow($0) ?? false }
        alerts.onPresent = { [weak self] in self?.alertIsOut() }
        alerts.onHide = { [weak self] in
            self?.close(.alert)
            self?.placeHandle()
        }
        alerts.onDismiss = { [weak self] in self?.alertIsGone() }
    }

    // MARK: Level

    private func present(_ reading: NotchGauge.Reading) {
        guard let model else { return }
        let notchScreen = model.overlay.overlayPanelController.placedScreen
        let shown = reading.display.flatMap { id in NSScreen.screens.first { $0.displayID == id } }
        guard let screen = shown ?? notchScreen ?? NSScreen.main else { return }
        let isHere = notchScreen.map { screen == $0 } ?? true
        contents.showsLevel = isHere
        otherContents.showsLevel = !isHere
        if isHere {
            close(&other)
            openMain(on: screen)
        } else {
            if other?.screen != screen { close(&other) }
            if other == nil { other = makeDrop(otherContents, on: screen, isNotch: false) }
            closeMainIfEmpty()
        }
    }

    private func levelIsGone() {
        contents.showsLevel = false
        otherContents.showsLevel = false
        closeHandle()
        close(&other)
        closeMainIfEmpty()
    }

    /// Over the part below the notch: beside the cutout, the notch is still
    /// there to be opened.
    private func placeHandle() {
        guard let model, let gauge = Optional(model.tools.context.gauge), gauge.isShown, gauge.isAdjustable,
              let reading = gauge.reading, let drop = contents.showsLevel ? main : other
        else { return closeHandle() }
        let place = place(on: drop.screen, isNotch: contents.showsLevel)
        let panel = handle ?? WindowPanel(hasShadow: false)
        if handle == nil {
            panel.contentView = LevelHandle(gauge: gauge) { [weak self] in
                self?.track ?? LevelTrack(look: .dial, meter: NotchLevelRow.meter(in: .row))
            }
        }
        handle = panel
        track = LevelTrack(look: model.levelLook, meter: NotchLevelRow.meter(in: place.layout))
        panel.setFrame(rowFrame(on: drop.screen, top: place.top, size: NotchLevelRow.size(in: place.layout)), display: true)
        panel.order(.above, relativeTo: drop.panel.windowNumber)
        model.overlay.overlayPanelController.levelArea = panel.frame
    }

    private func closeHandle() {
        guard let handle else { return }
        self.handle = nil
        handle.orderOut(nil)
        handle.contentView = nil
        model?.overlay.overlayPanelController.levelArea = nil
        model?.tools.context.gauge.letGo()
    }

    // MARK: Finished

    /// A finish that opens a card right away has no need of the row.
    private static let peekDelay: Duration = .milliseconds(140)

    private func peekChanged() {
        peekStart?.cancel()
        guard let peek = model?.finishedPeek else {
            contents.peek = nil
            close(.peek)
            placeHandle()
            cleanUpLater()
            return
        }
        if contents.peek != nil { return showPeek(peek) }
        peekStart = Task { [weak self] in
            try? await Task.sleep(for: Self.peekDelay)
            guard !Task.isCancelled else { return }
            self?.showPeek(peek)
        }
    }

    private func showPeek(_ peek: FinishedPeek) {
        guard let model, model.notchStatus != .opened, !model.isOverlayDisplayFullscreen else { return }
        let controller = model.overlay.overlayPanelController
        guard controller.isShowing, let screen = controller.placedScreen else { return }
        contents.peek = peek
        openMain(on: screen)
        placeButtons()
    }

    // MARK: Alert

    /// In a film, or on the lock screen, only the charger that was just
    /// plugged in is of interest; the opening flourish isn't talked over, and
    /// neither is a card that matters more.
    private func canShow(_ alert: SystemAlert) -> Bool {
        guard let model, !NSScreen.screens.isEmpty else { return false }
        let own = alert.kind.notchClass
        if model.isOverlayDisplayFullscreen { return own == .glance }
        guard model.notchStatus == .opened else { return true }
        return model.notchOpenReason != .boot && own.comesOut(beside: model.overlay.openCard)
    }

    private func alertIsOut() {
        guard let model, let screen = model.overlay.overlayPanelController.placedScreen ?? NSScreen.main else { return }
        contents.showsAlert = true
        openMain(on: screen)
        placeButtons()
    }

    private func alertIsGone() {
        contents.showsAlert = false
        closeMainIfEmpty()
    }

    /// To Vitals, which has the rest of the figures, if it's in the notch.
    private func openAlert() {
        guard let model else { return }
        model.tools.context.alerts.hide()
        if model.isTabVisible(.system) { model.tools.context.openNotch(.system) }
    }

    // MARK: Buttons

    private func placeButtons() {
        guard let model, let main else { return }
        // Opened, the notch says it all; the finished row doesn't come back
        // after.
        if contents.peek != nil, model.notchStatus == .opened {
            contents.peek = nil
            closePeekButton()
            cleanUpLater()
        }
        defer { placeHandle() }
        let alerts = model.tools.context.alerts, place = place(on: main.screen, isNotch: true)
        // Only what's on top can be clicked.
        let top = NotchDropSurface.shown(gauge: model.tools.context.gauge, alerts: alerts, contents: contents)
        if top == .peek, let peek = contents.peek {
            if buttonPeek != peek { close(.peek) }
            buttonPeek = peek
            self.place(.peek, top: place.top, size: FinishedPeekRow.size(for: peek, in: place.layout)) {
                DropButton(
                    label: { "\(peek.title). \(peek.detail)" }, hint: "Goes to the session",
                    onHover: { [weak model] in model?.holdFinishedPeek($0) },
                    onOpen: { [weak model] in model?.openFinishedPeek() }
                )
            }
        } else {
            close(.peek)
        }
        if top == .alert, let alert = alerts.current {
            let target = place.target(for: SystemAlertRow.size(for: alert, in: place.layout, charging: model.chargingStyle.look))
            self.place(.alert, top: target.top, size: target.size) {
                DropButton(
                    label: { [weak alerts] in alerts?.current?.spoken ?? "" }, hint: model.isTabVisible(.system) ? "Opens Vitals" : "Puts it away",
                    onHover: { [weak alerts] in alerts?.hold($0) },
                    onOpen: { [weak self] in self?.openAlert() }
                )
            }
        } else {
            close(.alert)
        }
    }

    private func place(on screen: NSScreen, isNotch: Bool) -> NotchDropSurface.Place {
        .init(
            outline: isNotch ? outline(on: screen) : nil, cutout: screen.isNotchedScreen ? screen.notchSize.width : 0,
            bareHeight: bareHeight(of: screen)
        )
    }

    private func rowFrame(on screen: NSScreen, top: CGFloat, size: PopupSize) -> CGRect {
        let frame = screen.frame
        return CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.maxY - top - size.height, width: size.width, height: size.height)
    }

    /// The view is made once: a new one under a resting pointer would forget
    /// it's there.
    private func place(_ row: Row, top: CGFloat, size: PopupSize, view: () -> DropButton) {
        guard let main else { return }
        let isNew = buttons[row] == nil, button = buttons[row] ?? WindowPanel(hasShadow: false)
        buttons[row] = button
        if isNew { button.setView(view()) }
        button.setFrame(rowFrame(on: main.screen, top: top, size: size), display: true)
        button.order(.above, relativeTo: main.panel.windowNumber)
    }

    /// The row is going by itself. A button that's gone can't say the pointer
    /// has left it, which is what the row's end was waiting for.
    private func closePeekButton() {
        guard buttons[.peek] != nil else { return }
        close(.peek)
        model?.holdFinishedPeek(false)
    }

    // MARK: Window

    /// Room for the outward curve at the top, and for the spring.
    static let margin: CGFloat = 40

    private func openMain(on screen: NSScreen) {
        cleanUp?.cancel()
        if main?.screen != screen { close(&main) }
        if main == nil { main = makeDrop(contents, on: screen, isNotch: true) }
    }

    private func outline(on screen: NSScreen) -> NotchOutline? {
        guard let model, !model.isOverlayDisplayFullscreen, model.overlay.overlayPanelController.isShowing else { return nil }
        return model.notchOutline
    }

    /// The hardware cutout's, 0 without one.
    private func bareHeight(of screen: NSScreen) -> CGFloat {
        guard let model, screen.isNotchedScreen else { return 0 }
        return screen.closedIslandHeight(density: model.islandDensity)
    }

    private func makeDrop(_ contents: Contents, on screen: NSScreen, isNotch: Bool) -> Drop? {
        guard let model else { return nil }
        let panel = WindowPanel(ignoresMouse: true, hasShadow: false)
        let drop = Drop(panel: panel, screen: screen)
        panel.setView(NotchDropSurface(
            gauge: model.tools.context.gauge, alerts: model.tools.context.alerts, contents: contents,
            outline: { [weak self] in isNotch ? self?.outline(on: screen) : nil },
            isStillDone: { [weak model] in model?.finishedPeek != nil },
            look: { [weak model] in model?.levelLook ?? .dial }, charging: { [weak model] in model?.chargingStyle ?? ChargingStyle() },
            cutout: screen.isNotchedScreen ? screen.notchSize.width : 0, bareHeight: bareHeight(of: screen),
            earRadius: model.islandNotchTopCurve ? IslandChromeMetrics.closedEarRadius : 0,
            onOutline: { [weak self] in
                guard isNotch, let self else { return }
                fit(drop)
                if !buttons.isEmpty || self.contents.peek != nil || handle != nil { placeButtons() }
            },
            onShown: { [weak self] in if isNotch { self?.placeButtons() } },
            onGrown: { [weak model] in if isNotch { model?.notchHasGrown = $0 } },
            onPeekGone: { [weak self] in if isNotch { self?.closePeekButton() } }
        ))
        fit(drop)
        if isNotch, let number = model.overlay.overlayPanelController.windowNumber, model.overlay.overlayPanelController.isShowing {
            panel.order(.below, relativeTo: number)
        } else {
            panel.orderFrontRegardless()
        }
        return drop
    }

    /// Hangs from the top of the screen and only grows: what's in it stays
    /// where it is.
    private func fit(_ drop: Drop) {
        let outline = outline(on: drop.screen), frame = drop.screen.frame, now = drop.panel.frame.size
        let needed = NotchDropSurface.room(for: outline, bareHeight: bareHeight(of: drop.screen))
        guard needed.width > now.width || needed.height > now.height else { return }
        let size = CGSize(
            width: min(frame.width, max(now.width, needed.width)),
            // The open notch changes height step by step as its tabs do.
            height: outline?.isOpen == true ? frame.height : min(frame.height, max(now.height, needed.height))
        )
        drop.panel.setFrame(
            CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.maxY - size.height, width: size.width, height: size.height),
            display: true
        )
    }

    /// Nothing is kept once it's all slid back.
    private func closeMainIfEmpty() {
        guard !contents.showsLevel, contents.peek == nil, !contents.showsAlert else { return }
        close(&main)
        model?.notchHasGrown = false
    }

    private func cleanUpLater() {
        cleanUp?.cancel()
        cleanUp = Task { [weak self] in
            try? await Task.sleep(for: NotchGauge.fade)
            guard !Task.isCancelled else { return }
            self?.closeMainIfEmpty()
        }
    }

    private func close(_ drop: inout Drop?) {
        drop?.panel.orderOut(nil)
        // What's in it holds on to the panel.
        drop?.panel.contentView = nil
        drop = nil
    }

    private func close(_ row: Row) {
        buttons.removeValue(forKey: row)?.orderOut(nil)
        if row == .peek { buttonPeek = nil }
    }
}

/// Black: the closed notch growing into one thing at a time, or that thing
/// hanging from the open one.
struct NotchDropSurface: View {
    /// What can come out, from the one that goes first. A level answers a key,
    /// and is soon gone again: the others wait behind it.
    enum Kind { case level, alert, peek }

    /// Where a popup goes, for what the notch is showing.
    struct Place {
        let join: NotchDropShape.Join
        let layout: PopupLayout
        /// Where its own part starts, down from the top of the screen: what's
        /// above that is the notch's.
        let top: CGFloat

        init(outline: NotchOutline?, cutout: CGFloat, bareHeight: CGFloat) {
            join = outline?.isOpen == true ? .open : .closed
            let height = outline?.height ?? bareHeight
            switch join {
            case .closed where cutout > 0: (layout, top) = (.wings(cutout: cutout, top: height), height)
            // Without a cutout it takes the notch's place.
            case .closed: (layout, top) = (.row, 0)
            case .open: (layout, top) = (.row, height)
            }
        }

        /// Where a pointer finds it: beside the cutout as well when there's
        /// next to nothing of it below.
        func target(for size: PopupSize) -> (top: CGFloat, size: PopupSize) {
            guard case .wings = layout, size.height < 12 else { return (top, size) }
            return (0, PopupSize(width: size.width, height: top + size.height))
        }
    }

    let gauge: NotchGauge
    let alerts: NotchAlerts
    let contents: NotchDropPresenter.Contents
    /// Nil with nothing of ours to grow from: the bare cutout, or the top of
    /// the screen.
    let outline: @MainActor () -> NotchOutline?
    /// What finished may be at work again before the row has gone.
    var isStillDone: @MainActor () -> Bool = { true }
    var look: @MainActor () -> NotchLevelLook = { .dial }
    var charging: @MainActor () -> ChargingStyle = { ChargingStyle() }
    var cutout: CGFloat = 0
    var bareHeight: CGFloat = 0
    var earRadius: CGFloat = 0
    var onOutline: @MainActor () -> Void = {}
    /// Another one is on top.
    var onShown: @MainActor () -> Void = {}
    /// The closed notch has become the popup, and what it showed makes way.
    var onGrown: @MainActor (Bool) -> Void = { _ in }
    /// The finished row is on its way back.
    var onPeekGone: @MainActor () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Follows what's wanted a step behind, so the first frame is the notch as
    /// it was.
    @State var out: Kind?
    /// Kept while it slides back.
    @State private var lastPeek: FinishedPeek?

    /// The most it takes, coming out of `outline`.
    static func room(for outline: NotchOutline?, bareHeight: CGFloat) -> CGSize {
        CGSize(
            width: (max(outline?.left ?? 0, outline?.right ?? 0, 270) + NotchDropPresenter.margin) * 2,
            height: (outline?.height ?? bareHeight) + NotchClass.notice.reach + NotchDropPresenter.margin
        )
    }

    static func shown(gauge: NotchGauge, alerts: NotchAlerts, contents: NotchDropPresenter.Contents) -> Kind? {
        if contents.showsLevel, gauge.isShown { return .level }
        if contents.showsAlert, alerts.isShown { return .alert }
        return contents.peek == nil ? nil : .peek
    }

    var body: some View {
        let outline = outline(), place = Place(outline: outline, cutout: cutout, bareHeight: bareHeight)
        let hasPeek = contents.peek != nil && outline?.isOpen != true && isStillDone()
        let top = Self.shown(gauge: gauge, alerts: alerts, contents: contents), wanted = top == .peek && !hasPeek ? nil : top
        drop(place, from: outline)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: wanted, initial: true) { _, wanted in
                guard out != wanted else { return }
                move(from: out, to: wanted) { out = wanted }
                onShown()
            }
            .onChange(of: contents.peek, initial: true) { _, peek in if let peek { lastPeek = peek } }
            .onChange(of: hasPeek) { had, has in if had, !has { onPeekGone() } }
            .onChange(of: out != nil && place.join == .closed) { _, hasGrown in onGrown(hasGrown) }
            .onChange(of: outline) { onOutline() }
    }

    /// It springs out of the notch. One becoming another, and the way back,
    /// don't.
    private func move(from old: Kind?, to new: Kind?, _ change: () -> Void) {
        withAnimation(
            reduceMotion ? .easeOut(duration: 0.15)
                : old == nil ? .spring(response: 0.36, dampingFraction: 0.72) : .smooth(duration: 0.3), change
        )
    }

    private func drop(_ place: Place, from outline: NotchOutline?) -> some View {
        let shape = shape(place, outline: outline)
        return shape
            .fill(V6Palette.ink)
            .overlay(alignment: .top) {
                popup(in: place.layout)
            }
            .clipShape(shape)
            .background { halo(shape, in: place) }
            // The open notch's popup is drawn from the edge it hangs from.
            .offset(y: place.join == .closed ? 0 : outline?.height ?? 0)
            .opacity(reduceMotion && out == nil ? 0 : 1)
            // As the notch itself moves between what it shows. The open one
            // resizes step by step, and is followed step by step.
            .animation(place.join == .closed ? NotchMotion.steady : nil, value: outline)
            // A line more or less in the same popup, unless it's on its way
            // out anyway.
            .transaction(value: size(of: out, in: place.layout)) { if $0.animation == nil { $0.animation = NotchMotion.steady } }
            .id(place.join)
            .transition(.opacity.animation(.easeOut(duration: 0.14)))
    }

    /// The charger's light. It comes on once the notch has grown, and goes
    /// before it's small again.
    @ViewBuilder
    private func halo(_ shape: NotchDropShape, in place: Place) -> some View {
        let style = charging()
        if out == .alert, let alert = alerts.current, alert.isAboutCharging, style.look != .meter, style.glow != .none {
            ChargeHalo(
                shape: shape, size: CGSize(width: shape.left + shape.right, height: shape.height + shape.drop), strength: style.glow.strength, alert: alert
            )
            .id(alerts.count)
            // None of it on the open notch itself.
            .mask { Rectangle().padding(.horizontal, -60).padding(.bottom, -60).padding(.top, place.join == .open ? 0 : -60) }
            .transition(.asymmetric(
                insertion: .opacity.animation(.easeOut(duration: 0.9).delay(reduceMotion ? 0 : 0.35)),
                removal: .opacity.animation(.easeOut(duration: 0.2))
            ))
        }
    }

    /// One becomes the other in place, as the notch takes its size.
    @ViewBuilder
    private func popup(in layout: PopupLayout) -> some View {
        ZStack(alignment: .top) {
            switch out {
            case .level:
                if let reading = gauge.reading {
                    NotchLevelRow(reading: reading, layout: layout, hand: gauge.hand, slack: gauge.slack)
                        .accessibilityHidden(gauge.isAdjustable)
                        .transition(comesAndGoes)
                }
            case .alert:
                if let alert = alerts.current {
                    SystemAlertRow(alert: alert, layout: layout, charging: charging().look)
                        // The next one plays from its start.
                        .id(alerts.count)
                        // It has a button over it.
                        .accessibilityHidden(true)
                        .transition(comesAndGoes)
                }
            case .peek:
                if let peek = contents.peek ?? lastPeek {
                    FinishedPeekRow(peek: peek, layout: layout)
                        .accessibilityHidden(true)
                        .transition(comesAndGoes)
                }
            case nil: EmptyView()
            }
        }
        .environment(\.levelLook, look())
    }

    private var comesAndGoes: AnyTransition {
        // The notch grows around it; it doesn't grow as well.
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.14)))
    }

    private func size(of kind: Kind?, in layout: PopupLayout) -> PopupSize? {
        switch kind {
        case .level: gauge.reading == nil ? nil : NotchLevelRow.size(in: layout)
        case .alert: alerts.current.map { SystemAlertRow.size(for: $0, in: layout, charging: charging().look) }
        case .peek: (contents.peek ?? lastPeek).map { FinishedPeekRow.size(for: $0, in: layout) }
        case nil: nil
        }
    }

    private func shape(_ place: Place, outline: NotchOutline?) -> NotchDropShape {
        // The bare cutout's own, a hair inside it.
        let bare = max(0, cutout / 2 - 2)
        let rest = outline ?? NotchOutline(left: bare, right: bare, height: bareHeight, radius: 10)
        let size = size(of: out, in: place.layout)
        let isClosed = place.join == .closed
        guard let size else {
            // Back to the notch as it is, or up behind the open one's edge.
            let half: CGFloat = rest.left + rest.right > 0 ? 98 : 0
            return NotchDropShape(
                join: place.join, left: isClosed ? rest.left : half, right: isClosed ? rest.right : half, height: isClosed ? rest.height : 0,
                radius: rest.radius, drop: 0, ear: isClosed && outline == nil ? 0 : earRadius
            )
        }
        let half = size.width / 2
        // Without a cutout it takes the notch's place, height and all.
        let covered = isClosed && cutout == 0 ? min(rest.height, size.height - 1) : 0
        return NotchDropShape(
            join: place.join, left: half, right: half, height: isClosed ? rest.height : 0, radius: rest.radius,
            drop: size.height - covered, ear: isClosed ? earRadius : 0
        )
    }
}

/// What a click on a row lands on; the row itself is drawn below.
private struct DropButton: View {
    /// Asked again as an alert's figures come in.
    let label: @MainActor () -> String
    let hint: String
    let onHover: (Bool) -> Void
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) { Color.black.opacity(0.004).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .onHover(perform: onHover)
            .accessibilityLabel(label())
            .accessibilityHint(hint)
    }
}
