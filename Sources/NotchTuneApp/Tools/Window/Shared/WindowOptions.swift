import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Reads and writes one feature's options, falling back to the default for
/// anything missing, out of range or of the wrong type.
struct OptionStore {
    let defaults: UserDefaults
    let prefix: String

    init(_ feature: ToolFeatureID, in defaults: UserDefaults) {
        self.defaults = defaults
        prefix = feature.defaultsPrefix
    }

    func bool(_ key: String, _ fallback: Bool) -> Bool {
        (defaults.object(forKey: prefix + key) as? NSNumber)?.boolValue ?? fallback
    }

    func number(_ key: String, _ fallback: Double, in range: ClosedRange<Double>) -> Double {
        guard let value = (defaults.object(forKey: prefix + key) as? NSNumber)?.doubleValue, value.isFinite else {
            return fallback
        }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        defaults.string(forKey: prefix + key).flatMap(T.init) ?? fallback
    }

    /// Bundle identifiers.
    func apps(_ key: String) -> [String] {
        let saved = defaults.array(forKey: prefix + key) as? [String] ?? []
        var seen = Set<String>()
        return saved.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func set(_ key: String, _ value: Any) {
        defaults.set(value, forKey: prefix + key)
    }
}

protocol WindowOptionSet: Equatable, Sendable {
    init()
    init(from store: OptionStore)
    func save(to store: OptionStore)
}

/// A feature's options: loaded when it starts, saved and applied the moment
/// one changes. Making one reads nothing.
@MainActor
@Observable
final class OptionBox<Options: WindowOptionSet> {
    @ObservationIgnored private let feature: ToolFeatureID
    @ObservationIgnored private let defaults: () -> UserDefaults
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored var onChange: ((Options) -> Void)?

    var value = Options() {
        didSet {
            guard isLoaded, value != oldValue else { return }
            value.save(to: OptionStore(feature, in: defaults()))
            onChange?(value)
        }
    }

    init(_ feature: ToolFeatureID, defaults: @escaping () -> UserDefaults) {
        self.feature = feature
        self.defaults = defaults
    }

    func load() {
        guard !isLoaded else { return }
        value = Options(from: OptionStore(feature, in: defaults()))
        isLoaded = true
    }
}

// MARK: - Settings rows

/// A slider with its value beside it, in the Settings rows' style.
struct WindowSliderRow: View {
    let title: String
    var subtitle: String?
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 50
    let label: (Double) -> String

    var body: some View {
        SettingsRow(title, subtitle: subtitle) {
            HStack(spacing: 10) {
                // Snapped here rather than with `step:`, which draws ticks.
                Slider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), in: range) {
                    Text(title)
                }
                .labelsHidden()
                .frame(width: 150)
                .accessibilityValue(label(value))
                Text(label(value))
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
            }
        }
    }

    static func seconds(_ milliseconds: Double) -> String {
        (milliseconds / 1000).formatted(.number.precision(.fractionLength(2))) + " s"
    }
}

/// An app named by its bundle identifier, for lists of chosen apps.
struct ListedApp: Identifiable, Equatable {
    let id: String
    let name: String

    /// The installed app's name, or the identifier when it's gone.
    @MainActor
    static func named(_ id: String) -> ListedApp {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            return ListedApp(id: id, name: id)
        }
        return ListedApp(id: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }

    @MainActor
    static func icon(_ id: String) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            return NSWorkspace.shared.icon(for: .applicationBundle)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// A list of apps: add from the running ones or the Applications folder,
/// remove with a click.
struct WindowAppListRow: View {
    let title: String
    let subtitle: String
    @Binding var apps: [String]

    var body: some View {
        SettingsStackedRow(title, subtitle: subtitle) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(apps.map(ListedApp.named)) { app in
                    HStack(spacing: 8) {
                        Image(nsImage: ListedApp.icon(app.id))
                            .resizable()
                            .frame(width: 20, height: 20)
                            .accessibilityHidden(true)
                        Text(app.name).font(.system(size: 13))
                        Spacer(minLength: 8)
                        Button { apps.removeAll { $0 == app.id } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Remove \(app.name)")
                            .accessibilityLabel("Remove \(app.name)")
                    }
                }
                Menu("Add App") {
                    ForEach(choices) { app in
                        Button(app.name) { apps.append(app.id) }
                    }
                    Divider()
                    Button("Choose from Applications…", action: choose)
                }
                .fixedSize()
                .accessibilityLabel("Add an app to \(title)")
            }
        }
    }

    private var choices: [ListedApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
            .compactMap { app in app.bundleIdentifier.map { ListedApp(id: $0, name: app.localizedName ?? $0) } }
            .filter { !apps.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let picked = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        apps += picked.filter { !apps.contains($0) }
    }
}
