import Foundation
import Observation

@MainActor
@Observable
final class QuickTogglesStore {
    struct Problem: Equatable {
        let toggle: QuickToggle
        let outcome: QuickToggleOutcome
    }

    var order: [QuickToggle] { didSet { saved.set("order", order.map(\.rawValue)) } }
    var hidden: Set<QuickToggle> { didSet { saved.set("hidden", hidden.map(\.rawValue).sorted()) } }
    var kept: [KeptVolume] { didSet { saved.encode("keptDisks", kept) } }

    private(set) var isDark = false
    private(set) var showsDesktopIcons = true
    private(set) var showsHiddenFiles = false
    private(set) var volumes: [QuickVolume] = []
    private(set) var running: Set<QuickToggle> = []
    private(set) var isAskingAboutTrash = false
    private(set) var problem: Problem?

    @ObservationIgnored private let saved: EverydayDefaults
    @ObservationIgnored private let system: QuickTogglesSystem
    @ObservationIgnored private var cancelObserving: EverydayCancel?
    @ObservationIgnored private var viewers = 0
    /// Told instead of the card when that isn't on screen.
    @ObservationIgnored var onUnseenProblem: ((Problem) -> Void)?

    init(defaults: UserDefaults, system: QuickTogglesSystem) {
        let saved = EverydayDefaults(defaults, .quickToggles)
        self.saved = saved
        self.system = system
        order = QuickTogglesMath.order(saved.strings("order"))
        hidden = Set((saved.strings("hidden") ?? []).compactMap(QuickToggle.init(rawValue:)))
        kept = saved.value("keptDisks", [KeptVolume].self) ?? []
    }

    var visible: [QuickToggle] { order.filter { !hidden.contains($0) } }

    /// The disks "Eject Disks" would eject.
    var ejectable: [QuickVolume] {
        volumes.filter { volume in !kept.contains { $0.id == volume.id } }
    }

    /// Lit, for the three that are a state; nil for the ones that act.
    func isOn(_ toggle: QuickToggle) -> Bool? {
        switch toggle {
        case .darkMode: isDark
        case .desktopIcons: showsDesktopIcons
        case .hiddenFiles: showsHiddenFiles
        default: nil
        }
    }

    func isAvailable(_ toggle: QuickToggle) -> Bool {
        !running.contains(toggle) && (toggle != .ejectDisks || !ejectable.isEmpty)
    }

    // MARK: Looking

    /// The card or its settings came on screen. Nothing is read or watched
    /// while neither is.
    func appear() {
        viewers += 1
        refresh()
        guard cancelObserving == nil else { return }
        cancelObserving = system.observe { [weak self] in self?.refresh() }
    }

    func disappear() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        cancelObserving?()
        cancelObserving = nil
        isAskingAboutTrash = false
        problem = nil
    }

    func refresh() {
        isDark = system.isDark()
        showsDesktopIcons = system.finderFlag(QuickTogglesMath.createDesktopKey, true)
        showsHiddenFiles = system.finderFlag(QuickTogglesMath.showAllFilesKey, false)
        Task { await readVolumes() }
    }

    private func readVolumes() async {
        let found = await system.volumes()
        if volumes != found { volumes = found }
    }

    /// From the search, with the card perhaps never on screen: the disks are
    /// looked for first. False with none to eject.
    func ejectWhatIsThere() async -> Bool {
        await readVolumes()
        guard !ejectable.isEmpty else { return false }
        press(.ejectDisks)
        return true
    }

    func stop() {
        viewers = 0
        disappear()
    }

    // MARK: Doing

    /// A click. The Trash asks first.
    func press(_ toggle: QuickToggle) {
        guard isAvailable(toggle) else { return }
        problem = nil
        switch toggle {
        case .emptyTrash:
            isAskingAboutTrash = true
        case .darkMode:
            let next = !system.isDark()
            run(toggle) { await self.system.setDark(next) }
        case .desktopIcons:
            let next = !system.finderFlag(QuickTogglesMath.createDesktopKey, true)
            run(toggle) { await self.system.setFinderFlag(QuickTogglesMath.createDesktopKey, next) }
        case .hiddenFiles:
            let next = !system.finderFlag(QuickTogglesMath.showAllFilesKey, false)
            run(toggle) { await self.system.setFinderFlag(QuickTogglesMath.showAllFilesKey, next) }
        case .ejectDisks:
            let disks = ejectable
            run(toggle) { await self.system.eject(disks) }
        case .lockScreen:
            system.lockScreen()
        case .screenOff:
            run(toggle) { await self.system.screenOff() }
        case .screenSaver:
            system.screenSaver()
        }
    }

    func answerTrash(_ empties: Bool) {
        guard isAskingAboutTrash else { return }
        isAskingAboutTrash = false
        guard empties else { return }
        run(.emptyTrash) { await self.system.emptyTrash() }
    }

    func dismissProblem() { problem = nil }

    private func run(_ toggle: QuickToggle, _ action: @escaping @MainActor () async -> QuickToggleOutcome) {
        guard running.insert(toggle).inserted else { return }
        Task {
            let outcome = await action()
            running.remove(toggle)
            if outcome != .done {
                let problem = Problem(toggle: toggle, outcome: outcome)
                // On the card, if there's one to see.
                if viewers == 0, let onUnseenProblem { onUnseenProblem(problem) } else { self.problem = problem }
            }
            refresh()
        }
    }

    // MARK: Settings

    func move(_ toggle: QuickToggle, by offset: Int) {
        guard let index = order.firstIndex(of: toggle), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
    }

    func setKept(_ isKept: Bool, id: String, name: String) {
        kept.removeAll { $0.id == id }
        if isKept { kept.append(KeptVolume(id: id, name: name)) }
    }

    /// Connected disks and kept ones that aren't connected now.
    var keepable: [KeptVolume] {
        let connected = volumes.map { KeptVolume(id: $0.id, name: $0.name) }
        return connected + kept.filter { disk in !connected.contains { $0.id == disk.id } }
    }
}
