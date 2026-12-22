import Foundation

/// Rex, a terminal whose server keeps the panes ("blocks") and whose app
/// shows them. It names each pane in the environment of what runs there.
public enum RexTerminal {
    public static let name = "Rex"

    /// Whether a hook runs in a Rex pane. tmux replaces `TERM_PROGRAM`, so
    /// inside it the pane's own id tells. Any other terminal's name wins: a
    /// program started from Rex passes `REX_BLOCK` on.
    static func isHost(_ environment: [String: String]) -> Bool {
        switch environment["TERM_PROGRAM"]?.lowercased() {
        case "rex": true
        case nil, "", "tmux", "screen": blockID(environment["REX_BLOCK"]) != nil
        default: false
        }
    }

    /// The pane id, if it looks like one ("block:" and a UUID). It becomes an
    /// argument of Rex's command line tool, so nothing else passes.
    public static func blockID(_ value: String?) -> String? {
        guard let value, value.hasPrefix("block:"), UUID(uuidString: String(value.dropFirst(6))) != nil else { return nil }
        return value
    }
}
