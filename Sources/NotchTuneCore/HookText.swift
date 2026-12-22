import Foundation

/// One line of at most `limit` characters, for a card. Nil when there's
/// nothing to show.
func clipped(_ value: String?, limit: Int = 110) -> String? {
    guard let value else {
        return nil
    }

    let line = value
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\t", with: " ")
        .split(separator: " ", omittingEmptySubsequences: true)
        .joined(separator: " ")

    guard !line.isEmpty else {
        return nil
    }

    guard line.count > limit else {
        return line
    }

    return "\(line.prefix(limit - 1))…"
}

extension CodexHookJSONValue {
    var stringValue: String? {
        if case let .string(value) = self { value } else { nil }
    }

    var boolValue: Bool? {
        if case let .boolean(value) = self { value } else { nil }
    }

    /// The value as someone would read it, keys in order.
    var rendered: String {
        switch self {
        case let .string(text):
            return text
        case let .number(number):
            return String(number)
        case let .boolean(flag):
            return flag ? "true" : "false"
        case .null:
            return "null"
        case let .array(items):
            return "[\(items.map(\.rendered).joined(separator: ", "))]"
        case let .object(object):
            let pairs = object.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.rendered)" }
            return "{\(pairs.joined(separator: ", "))}"
        }
    }
}
