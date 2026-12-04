import Foundation

/// The Mac's public IP address, looked up only when the user clicks Show:
/// one HTTPS GET to api.ipify.org. Kept in memory only, and dropped as soon
/// as the network changes (the address may no longer be theirs). Nothing
/// else in the System tab touches the network.
@MainActor
@Observable
final class PublicIPLookup {
    enum State: Equatable {
        case hidden
        case loading
        case shown(String)
        case failed
    }

    private(set) var state: State = .hidden

    /// The network the shown (or loading) address belongs to.
    @ObservationIgnored private var networkIdentity: String?
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private let fetch: @Sendable () async throws -> String

    init(fetch: @escaping @Sendable () async throws -> String = PublicIPLookup.fetchFromIpify) {
        self.fetch = fetch
    }

    /// Show (or Retry): starts one lookup unless one is already running.
    func show() {
        guard state != .loading else { return }
        state = .loading
        lookup = Task { [weak self, fetch] in
            let result: State
            do {
                result = .shown(try await fetch())
            } catch {
                result = .failed
            }
            guard !Task.isCancelled, let self, self.state == .loading else { return }
            self.state = result
        }
    }

    /// Called whenever the network details refresh. A different primary
    /// interface or local address forgets the address (and stops a lookup
    /// in flight); the first report just records the network.
    func networkChanged(identity: String) {
        defer { networkIdentity = identity }
        guard let networkIdentity, networkIdentity != identity else { return }
        clear()
    }

    func clear() {
        lookup?.cancel()
        lookup = nil
        state = .hidden
    }

    /// One uncached GET on an ephemeral session (no cookies, nothing on
    /// disk). The reply must be a bare IPv4 or IPv6 address.
    nonisolated static func fetchFromIpify() async throws -> String {
        var request = URLRequest(
            url: URL(string: "https://api.ipify.org")!,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: 8
        )
        request.httpMethod = "GET"
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let address = parseAddress(data) else {
            throw URLError(.badServerResponse)
        }
        return address
    }

    /// The trimmed body if it's an IP address, else nil (a captive portal's
    /// HTML page, say).
    nonisolated static func parseAddress(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty, text.count <= 45 else { return nil }
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, text, &v4) == 1 || inet_pton(AF_INET6, text, &v6) == 1 {
            return text
        }
        return nil
    }
}
