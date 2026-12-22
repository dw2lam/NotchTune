import Foundation

/// App volume, sound outputs, microphones and the Music app blocker.
enum AudioTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        let hub = AudioHub(hardware: LiveAudioHardware())
        return [
            VolumeMixerModule(context: context, hub: hub),
            OutputSwitcherModule(context: context, hub: hub),
            MicToolsModule(context: context, hub: hub),
            MusicBlockerModule(context: context),
        ]
    }
}

/// One feature's saved options. A value of the wrong type reads as if it
/// was never set.
struct AudioOptions {
    let feature: ToolFeatureID
    let defaults: UserDefaults

    func value<T>(_ name: String, _ fallback: T) -> T {
        defaults.object(forKey: feature.defaultsPrefix + name) as? T ?? fallback
    }

    func data(_ name: String) -> Data? { defaults.data(forKey: feature.defaultsPrefix + name) }

    /// Nil forgets it.
    func save(_ value: Any?, _ name: String) {
        if let value {
            defaults.set(value, forKey: feature.defaultsPrefix + name)
        } else {
            defaults.removeObject(forKey: feature.defaultsPrefix + name)
        }
    }
}
