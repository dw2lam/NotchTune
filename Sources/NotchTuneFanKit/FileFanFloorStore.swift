import Foundation

/// Floor-only Macs: the original minimum of each fan whose floor was raised,
/// in a small JSON file, so a helper that crashed can still restore it.
public final class FileFanFloorStore: FanFloorStore {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> [Int: Double] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in
            Int(key).map { ($0, value) }
        })
    }

    public func save(_ floors: [Int: Double]) {
        if floors.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoded = Dictionary(uniqueKeysWithValues: floors.map { (String($0.key), $0.value) })
        guard let data = try? JSONEncoder().encode(encoded) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
