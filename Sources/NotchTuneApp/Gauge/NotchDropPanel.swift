import AppKit
import SwiftUI

/// Hangs things from the notch for a moment: the level a key is changing,
/// what just finished, and what the Mac has to say. They share a window of their own, just under the
/// notch's: the notch keeps its place and its content on top, and a
/// full-screen app, which hides the notch, still gets the level.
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

    /// The level's row is under whatever else hangs there.
    private func placeHandle() {
        guard let model, let gauge = Optional(model.tools.context.gauge), gauge.isShown, gauge.isAdjustable,
              let reading = gauge.reading, let drop = contents.showsLevel ? main : other
        else { return closeHandle() }
        var top = bareHeight(of: drop.screen)
        if contents.showsLevel {
            top = rowsTop(on: drop.screen)
            if contents.peek != nil, model.notchStatus != .opened { top += FinishedPeekRow.height }
            let alerts = model.tools.context.alerts
            if contents.showsAlert, alerts.isShown, let alert = alerts.current { top += SystemAlertRow.height(for: alert) }
        }
        let panel = handle ?? WindowPanel(hasShadow: false)
        if handle == nil { panel.contentView = LevelHandle(gauge: gauge) { [weak model] in model?.levelLook ?? .dial } }
        handle = panel
        panel.setFrame(
            rowFrame(on: drop.screen, top: top, size: CGSize(width: NotchLevelRow.width, height: NotchLevelRow.height(for: reading))),
            display: true
        )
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
    /// plugged in is of interest; the opening flourish isn't talked over.
    private func canShow(_ alert: SystemAlert) -> Bool {
        guard let model, !NSScreen.screens.isEmpty else { return false }
        if model.isOverlayDisplayFullscreen { return alert.kind == .charging }
        return model.notchStatus != .opened || model.notchOpenReason != .boot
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
        var top = rowsTop(on: main.screen)
        if let peek = contents.peek {
            if buttonPeek != peek { close(.peek) }
            buttonPeek = peek
            place(.peek, top: top, size: CGSize(width: FinishedPeekRow.width(for: peek), height: FinishedPeekRow.height)) {
                DropButton(
                    label: { "\(peek.title). \(peek.detail)" }, hint: "Goes to the session",
                    onHover: { [weak model] in model?.holdFinishedPeek($0) },
                    onOpen: { [weak model] in model?.openFinishedPeek() }
                )
            }
            top += FinishedPeekRow.height
        } else {
            close(.peek)
        }
        let alerts = model.tools.context.alerts
        if contents.showsAlert, let alert = alerts.current {
            place(.alert, top: top, size: CGSize(width: SystemAlertRow.width(for: alert), height: SystemAlertRow.height(for: alert))) {
                DropButton(
                    label: { [weak alerts] in alerts?.current?.spoken ?? "" }, hint: model.isTabVisible(.system) ? "Opens Vitals" : "Puts it away",
                    onHover: { [weak alerts] in alerts?.hold($0) },
                    onOpen: { [weak self] in self?.openAlert() }
                )
            }
        }
    }

    /// Where the first row starts.
    private func rowsTop(on screen: NSScreen) -> CGFloat {
        let outline = outline(on: screen)
        return NotchDropSurface.top(of: outline, bareHeight: bareHeight(of: screen)) + (outline?.isGlass == true ? NotchDropShape.gap : 0)
    }

    private func rowFrame(on screen: NSScreen, top: CGFloat, size: CGSize) -> CGRect {
        let frame = screen.frame
        return CGRect(x: (frame.midX - size.width / 2).rounded(), y: frame.maxY - top - size.height, width: size.width, height: size.height)
    }

    /// The view is made once: a new one under a resting pointer would forget
    /// it's there.
    private func place(_ row: Row, top: CGFloat, size: CGSize, view: () -> DropButton) {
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

    /// Room for the outward curve at the top, and for the give.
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
            look: { [weak model] in model?.levelLook ?? .dial },
            cutout: screen.isNotchedScreen ? screen.notchSize.width : 0, bareHeight: bareHeight(of: screen),
            earRadius: model.islandNotchTopCurve ? IslandChromeMetrics.closedEarRadius : 0,
            onOutline: { [weak self] in
                guard isNotch, let self else { return }
                fit(drop)
                if !buttons.isEmpty || self.contents.peek != nil || handle != nil { placeButtons() }
            },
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
        if !contents.showsLevel, contents.peek == nil, !contents.showsAlert { close(&main) }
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

/// Black, growing out of whatever the notch is showing and following it.
struct NotchDropSurface: View {
    let gauge: NotchGauge
    let alerts: NotchAlerts
    let contents: NotchDropPresenter.Contents
    /// Nil with nothing of ours to hang from: the bare cutout, or the top of
    /// the screen.
    let outline: @MainActor () -> NotchOutline?
    /// What finished may be at work again before the row has gone.
    var isStillDone: @MainActor () -> Bool = { true }
    var look: @MainActor () -> NotchLevelLook = { .dial }
    var cutout: CGFloat = 0
    var bareHeight: CGFloat = 0
    var earRadius: CGFloat = 0
    var onOutline: @MainActor () -> Void = {}
    /// The finished row is on its way back.
    var onPeekGone: @MainActor () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Follow what's wanted a step behind, so the first frame is the notch as
    /// it was.
    @State var isLevelOut = false
    @State var isPeekOut = false
    @State var isAlertOut = false
    @State private var give = LevelGive()
    @State private var release: Task<Void, Never>?
    /// Kept while it slides back.
    @State private var lastPeek: FinishedPeek?

    /// Where the drop starts, down from the top of the screen.
    static func top(of outline: NotchOutline?, bareHeight: CGFloat) -> CGFloat { outline?.height ?? bareHeight }

    /// The most it takes, hanging from `outline`.
    static func room(for outline: NotchOutline?, bareHeight: CGFloat) -> CGSize {
        let reach = max(outline?.left ?? 0, outline?.right ?? 0, 190)
        return CGSize(
            width: (reach + NotchDropPresenter.margin) * 2,
            height: top(of: outline, bareHeight: bareHeight) + FinishedPeekRow.height + SystemAlertRow.tallest + NotchLevelRow.namedHeight
                + NotchDropShape.gap + NotchDropPresenter.margin
        )
    }

    var body: some View {
        let outline = outline()
        let wantsLevel = gauge.isShown && contents.showsLevel
        let wantsPeek = contents.peek != nil && outline?.isOpen != true && isStillDone()
        let wantsAlert = alerts.isShown && contents.showsAlert
        // The press that brings it out is its growing; two springs starting
        // at once would be the quicker one's.
        let wasOut = isLevelOut
        drop(from: outline)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: contents.peek, initial: true) { _, peek in if let peek { lastPeek = peek } }
            .onChange(of: wantsLevel, initial: true) { _, wants in move(wants) { isLevelOut = wants } }
            .onChange(of: wantsPeek, initial: true) { wanted, wants in
                move(wants) { isPeekOut = wants }
                if wanted, !wants { onPeekGone() }
            }
            .onChange(of: wantsAlert, initial: true) { _, wants in move(wants) { isAlertOut = wants } }
            .onChange(of: outline) { onOutline() }
            .onChange(of: gauge.presses) { _, presses in if wasOut { press(presses) } }
            .onChange(of: gauge.hand != .away) { _, isHeld in hold(isHeld) }
            .onDisappear { release?.cancel() }
    }

    /// In at a press, and out again with a bounce; held in while the key
    /// repeats. Springs of its own rather than keyframes, which would take
    /// over the growing and the turning that start with the same press.
    private func press(_ presses: NotchGauge.Presses) {
        guard !reduceMotion else { return }
        let push: CGFloat = switch presses.limit {
        case .top: 5
        case .bottom: -5
        case nil: 0
        }
        withAnimation(.spring(response: 0.12, dampingFraction: 0.9)) { give = LevelGive(squish: 1, push: push) }
        release?.cancel()
        release = Task {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.42)) { give = LevelGive() }
        }
    }

    /// Pressed in for as long as there's a hand on it.
    private func hold(_ isHeld: Bool) {
        guard !reduceMotion else { return }
        release?.cancel()
        withAnimation(.spring(response: 0.26, dampingFraction: 0.6)) { give = LevelGive(squish: isHeld ? 0.7 : 0) }
    }

    private func move(_ grows: Bool, _ change: () -> Void) {
        withAnimation(
            reduceMotion ? .easeOut(duration: 0.15)
                : grows ? .spring(response: 0.36, dampingFraction: 0.68) : .smooth(duration: 0.3), change
        )
    }

    @ViewBuilder
    private func drop(from outline: NotchOutline?) -> some View {
        let join: NotchDropShape.Join = outline?.isGlass == true ? .floating : outline?.isOpen == true ? .open : .closed
        let shape = shape(join, outline: outline)
        shape
            .fill(V6Palette.ink)
            .overlay(alignment: .top) {
                rows
                    .padding(.top, (join == .closed ? shape.outline.height : 0) + (join == .floating ? NotchDropShape.gap : 0))
            }
            .clipShape(shape)
            // Everything but the closed notch's own outline is drawn from the
            // edge it hangs from.
            .offset(y: join == .closed ? 0 : outline?.height ?? 0)
            .opacity(reduceMotion && !isLevelOut && !isPeekOut && !isAlertOut ? 0 : 1)
            // As the notch itself moves between what it shows. The open one
            // resizes step by step, and is followed step by step.
            .animation(join == .closed ? .spring(response: 0.35, dampingFraction: 0.85) : nil, value: outline)
            .id(join)
            .transition(.opacity.animation(.easeOut(duration: 0.14)))
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if let peek = contents.peek ?? lastPeek, isPeekOut || contents.peek != nil {
                FinishedPeekRow(peek: peek)
                    .modifier(DropRow(isOut: isPeekOut, height: FinishedPeekRow.height))
                    // It has a button over it.
                    .accessibilityHidden(true)
            }
            if contents.showsAlert, let alert = alerts.current {
                SystemAlertRow(alert: alert)
                    .environment(\.levelLook, look())
                    // The next one plays from its start.
                    .id(alerts.count)
                    .modifier(DropRow(isOut: isAlertOut, height: SystemAlertRow.height(for: alert)))
                    .accessibilityHidden(true)
            }
            if contents.showsLevel, let reading = gauge.reading {
                NotchLevelRow(reading: reading, give: give, isTurning: gauge.hand == .turning)
                    .environment(\.levelLook, look())
                    .accessibilityHidden(gauge.isAdjustable)
                    .modifier(DropRow(isOut: isLevelOut, height: NotchLevelRow.height(for: reading)))
            }
        }
    }

    private func shape(_ join: NotchDropShape.Join, outline: NotchOutline?) -> NotchDropShape {
        // The bare cutout's own, a hair inside it.
        let outline = outline ?? NotchOutline(left: max(0, cutout / 2 - 2), right: max(0, cutout / 2 - 2), height: bareHeight, radius: 10)
        let level = isLevelOut ? gauge.reading.map(NotchLevelRow.height(for:)) ?? 0 : 0
        let peek = isPeekOut ? contents.peek ?? lastPeek : nil
        let alert = isAlertOut && contents.showsAlert ? alerts.current : nil
        var drop = level + (peek == nil ? 0 : FinishedPeekRow.height) + (alert.map(SystemAlertRow.height(for:)) ?? 0)
        if drop > 0, join == .floating { drop += NotchDropShape.gap }
        if isLevelOut { drop += give.squish * 5 }

        let rest = outline.left + outline.right > 0 ? min(outline.left, outline.right, 98) : 98
        let half = drop == 0 ? rest : max(
            isLevelOut ? NotchLevelRow.width / 2 : 0, peek.map { FinishedPeekRow.width(for: $0) / 2 } ?? 0,
            alert.map { SystemAlertRow.width(for: $0) / 2 } ?? 0,
            // A wide cutout still shows it growing out.
            join == .closed && cutout > 0 ? cutout / 2 + 24 : 0
        ) - give.squish * 2
        /// About as wide as the notch, it's exactly as wide.
        func side(_ reach: CGFloat) -> CGFloat {
            join == .closed && drop > 0 && reach > half && reach - half < 26 ? reach : half
        }
        return NotchDropShape(
            join: join, outline: outline, left: side(outline.left), right: side(outline.right), drop: drop,
            ear: drop == 0 && self.outline() == nil ? 0 : earRadius
        )
    }
}

/// A row that comes down with the drop.
private struct DropRow: ViewModifier {
    let isOut: Bool
    let height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isOut || reduceMotion ? 1 : 0.88, anchor: .top)
            .opacity(isOut ? 1 : 0)
            .frame(height: isOut ? height : 0, alignment: .top)
            // Still coming down, it doesn't run into the row below.
            .clipped()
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
