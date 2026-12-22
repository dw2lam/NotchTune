import SwiftUI

/// Under a feature in Settings: the app it can take over from, then how the
/// switch went and the way back.
struct TakeoverNote: View {
    var host: ToolHost
    let id: ToolFeatureID

    private var takeover: Takeover { host.takeover }

    var body: some View {
        if let made = takeover.switches[id] {
            row(made.app) { result(made) } buttons: { after(made) }
        } else if let app = takeover.offer(id) {
            let clashes = takeover.isClashing(id)
            row(app) {
                Text(clashes ? "\(app.name) is open too" : "You have \(app.name)")
                    .font(.system(size: 13, weight: .semibold))
                Text(Self.offer(app, clashes: clashes))
                    .font(SettingsMetrics.rowSubtitleFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } buttons: {
                Button("Switch") { Task { await takeover.takeOver(id) } }
                    .help("Turns this on, copies your setup where it can, and quits \(app.name)")
                    .accessibilityLabel("Switch from \(app.name)")
            }
        }
    }

    @ViewBuilder
    private func result(_ made: Takeover.Switch) -> some View {
        Text(Self.title(made))
            .font(.system(size: 13, weight: .semibold))
        Text(Self.detail(made))
            .font(SettingsMetrics.rowSubtitleFont)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func after(_ made: Takeover.Switch) -> some View {
        switch made.stage {
        case .needsPermission: Button("Allow…") { takeover.askAgain(id) }
        case .quitting: EmptyView()
        case .stillOpen: Button("Try Again") { Task { await takeover.quitAgain(id) } }
        case .done: Button("Login Items…", action: takeover.openLoginItems)
        }
        Button("Go Back") { takeover.goBack(id) }
            .accessibilityLabel("Go back to \(made.app.name)")
    }

    static func offer(_ app: SimilarApp, clashes: Bool) -> String {
        let start = clashes ? "The two get in each other's way. NotchTune can take over" : "NotchTune can take over"
        let what = app.id == RectangleSetup.bundleID ? "\(start), with the same shortcuts and snap areas" : start
        return (app.beyond.map { "\(what), all but \($0)" } ?? what) + ". You can go back at any time."
    }

    static func title(_ made: Takeover.Switch) -> String {
        switch made.stage {
        case let .needsPermission(kind): "Allow \(kind.title) to finish"
        case .quitting: "Closing \(made.app.name)…"
        case .stillOpen: "\(made.app.name) is still open"
        case .done: "Took over from \(made.app.name)"
        }
    }

    static func detail(_ made: Takeover.Switch) -> String {
        switch made.stage {
        case .needsPermission: "\(made.app.name) stays open until NotchTune can do its job in every app."
        case .quitting: made.note ?? ""
        case .stillOpen: "Close whatever it's asking, then try again."
        case .done:
            [made.note, "If \(made.app.name) opens when you log in, turn that off in Login Items."].compactMap(\.self).joined(separator: " ")
        }
    }

    private func row(
        _ app: SimilarApp, @ViewBuilder text: () -> some View, @ViewBuilder buttons: () -> some View
    ) -> some View {
        HStack(spacing: 12) {
            Image(nsImage: ListedApp.icon(app.id))
                .resizable()
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) { text() }
            Spacer(minLength: 8)
            HStack(spacing: 6) { buttons() }
                .fixedSize()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SettingsTheme.paper.opacity(0.055)))
        .padding(.bottom, 12)
    }
}
