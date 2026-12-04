import Foundation

/// Accepts XPC connections for the helper. Each connection gets its own
/// client ID; when it's invalidated (the app quit or crashed), the handler
/// hands the fans back if that client held them.
///
/// `clientRequirement` is a code-signing requirement every client must
/// satisfy (checked by XPC itself on each message, macOS 13+). Nil accepts
/// anyone, which only the tests and the unprivileged self-test use.
public final class FanHelperService: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public let handler: FanCommandHandler
    private let clientRequirement: String?

    public init(handler: FanCommandHandler, clientRequirement: String?) {
        self.handler = handler
        self.clientRequirement = clientRequirement
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        if let clientRequirement {
            connection.setCodeSigningRequirement(clientRequirement)
        }
        let client = UUID()
        connection.exportedInterface = .fanHelper()
        connection.exportedObject = FanHelperExportedObject(handler: handler, client: client)
        let handler = handler
        connection.invalidationHandler = { handler.clientDisconnected(client) }
        connection.interruptionHandler = { handler.clientDisconnected(client) }
        connection.resume()
        return true
    }
}

/// One connection's view of the handler.
final class FanHelperExportedObject: NSObject, FanHelperXPCProtocol, @unchecked Sendable {
    private let handler: FanCommandHandler
    private let client: FanCommandHandler.ClientID

    init(handler: FanCommandHandler, client: FanCommandHandler.ClientID) {
        self.handler = handler
        self.client = client
    }

    func helperVersion(withReply reply: @escaping @Sendable (Int) -> Void) {
        reply(handler.version())
    }

    func readFans(withReply reply: @escaping @Sendable (Data) -> Void) {
        reply(handler.readFans(from: client).encoded())
    }

    func setFanMode(_ fan: Int, manual: Bool, withReply reply: @escaping @Sendable (Data) -> Void) {
        reply(handler.setMode(from: client, fan: fan, manual: manual).encoded())
    }

    func setFanTarget(_ fan: Int, rpm: Double, withReply reply: @escaping @Sendable (Data) -> Void) {
        reply(handler.setTarget(from: client, fan: fan, rpm: rpm).encoded())
    }

    func resetAllFans(withReply reply: @escaping @Sendable (Data) -> Void) {
        reply(handler.resetAll(from: client).encoded())
    }

    func heartbeat(withReply reply: @escaping @Sendable (Bool) -> Void) {
        reply(handler.heartbeat(from: client))
    }
}
