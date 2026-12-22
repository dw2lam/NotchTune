import ScriptingBridge

/// The scripting handle on a player app, by bundle ID.
final class MusicScriptingHandle {
    private let bundleID: String
    private var application: SBApplication?

    init(bundleID: String) {
        self.bundleID = bundleID
    }

    /// `nil` while the app isn't installed; looked for again each time, so
    /// installing it later is enough.
    var app: SBApplication? {
        if application == nil {
            application = SBApplication(bundleIdentifier: bundleID)
        }
        return application
    }
}
