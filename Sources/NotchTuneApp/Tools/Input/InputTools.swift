import SwiftUI

enum InputTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        modules(InputHub(defaults: context.defaults, permissions: context.permissions))
    }

    /// The features share their event taps, so they share one hub.
    @MainActor
    static func modules(_ hub: InputHub) -> [any ToolModule] {
        features.map { InputModule(id: $0, hub: hub) }
    }

    static let features: [ToolFeatureID] = [
        .smoothScroll, .linearScroll, .scrollDirection, .sidewaysScroll, .pointerAcceleration, .sideButtons,
        .mouseButtons, .middleClick, .clickFilter, .keyDebounce, .superKey,
    ]
}

@MainActor
final class InputModule: ToolModule {
    let id: ToolFeatureID
    private let hub: InputHub

    init(id: ToolFeatureID, hub: InputHub) {
        self.id = id
        self.hub = hub
    }

    /// Why this can't work on the running macOS.
    var unavailableReason: String? {
        id == .middleClick && !hub.canUseTouches
            ? "This version of macOS doesn't tell apps how many fingers are on the trackpad." : nil
    }

    func start() {
        if unavailableReason == nil { hub.start(id) }
    }

    func stop() { hub.stop(id) }
    func prepareForQuit() { hub.quit(id) }

    var settingsView: AnyView? {
        switch id {
        case .smoothScroll: AnyView(SmoothScrollOptions(hub: hub))
        case .linearScroll: AnyView(LinearScrollOptions(hub: hub))
        case .scrollDirection: AnyView(ScrollDirectionOptions(hub: hub))
        case .sidewaysScroll: AnyView(SidewaysScrollOptions(hub: hub))
        case .sideButtons: AnyView(SideButtonsOptions(hub: hub))
        case .mouseButtons: AnyView(MouseButtonsOptions(hub: hub))
        case .middleClick: AnyView(MiddleClickOptions(hub: hub))
        case .clickFilter: AnyView(ClickFilterOptions(hub: hub))
        case .keyDebounce: AnyView(KeyDebounceOptions(hub: hub))
        case .superKey: AnyView(SuperKeyOptions(hub: hub))
        // On or off is all there is to it.
        default: nil
        }
    }
}
