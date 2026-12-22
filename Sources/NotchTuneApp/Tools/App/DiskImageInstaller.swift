// Ported from Vorssaint (Sources/Vorssaint/Services/DiskImageInstaller), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import Observation

/// An app found on a disk image, checked and ready to copy.
struct DiskImageApp: Identifiable, Equatable, Sendable {
    let app: InstalledApp
    /// Who signed it, or nil if nobody did.
    var signer: String?
    /// The signature doesn't match what's in the bundle.
    var isDamaged = false
    /// Tells this exact build from any other with the same name and version.
    var fingerprint = ""
    var id: String { app.path }

    /// Whether `copy` is what was checked and shown, now somewhere else.
    func matches(_ copy: DiskImageApp) -> Bool {
        copy.app.bundleID == app.bundleID && copy.app.version == app.version && copy.app.build == app.build
            && copy.signer == signer && copy.fingerprint == fingerprint && (isDamaged || !copy.isDamaged)
    }
}

struct DiskImage: Equatable, Sendable {
    /// The .dmg file and what it was when opened.
    let path: String
    let identity: FileIdentity?
    let mountPoint: String
    /// Mounted by NotchTune, which then also ejects it.
    let isOurs: Bool
    var name: String { (path as NSString).lastPathComponent }
}

enum DiskImages {
    static func attach(_ path: String) -> AppToolCommand {
        // Verification stays on; it can take a while for a big image.
        AppToolCommand("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-plist", path], timeout: 600)
    }
    static func detach(_ mountPoint: String) -> AppToolCommand { AppToolCommand("/usr/bin/hdiutil", ["detach", mountPoint], timeout: 60) }
    static let info = AppToolCommand("/usr/bin/hdiutil", ["info", "-plist"], timeout: 20)

    private static func plist(_ data: Data) -> [String: Any]? {
        // Images with a licence print it before the property list.
        let start = data.range(of: Data("<?xml".utf8))?.lowerBound ?? data.startIndex
        return try? PropertyListSerialization.propertyList(from: data[start...], options: [], format: nil) as? [String: Any]
    }

    static func mountPoint(fromAttach data: Data) -> String? {
        mountPoints(plist(data)?["system-entities"]).first
    }

    private static func mountPoints(_ entities: Any?) -> [String] {
        (entities as? [[String: Any]] ?? []).compactMap { $0["mount-point"] as? String }.filter { $0.hasPrefix("/") }
    }

    /// Every mounted image file, from `hdiutil info`.
    static func mounted(_ data: Data) -> [(image: String, mountPoints: [String])] {
        (plist(data)?["images"] as? [[String: Any]] ?? []).compactMap { image in
            guard let path = image["image-path"] as? String, path.hasPrefix("/") else { return nil }
            return (path, mountPoints(image["system-entities"]))
        }
    }

    /// Complete app bundles at the top of the volume. A link (as to the
    /// Applications folder) is never followed.
    static func apps(on volume: String) -> [InstalledApp] {
        SafePath.names(in: volume).compactMap { name in
            let path = volume + "/" + name
            guard isAppName(name), SafePath.isFolder(path), let app = InstalledApps.read(path),
                  let info = InstalledApps.info(path), ["APPL", nil].contains(info["CFBundlePackageType"] as? String),
                  let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty, !executable.contains("/") else { return nil }
            let binary = path + "/Contents/MacOS/" + executable
            guard SafePath.isReal(binary, below: path), !SafePath.isFolder(binary) else { return nil }
            return app
        }
    }

    static func packages(on volume: String) -> [String] {
        SafePath.names(in: volume).filter { ["pkg", "mpkg"].contains(($0 as NSString).pathExtension.lowercased()) }.map { volume + "/" + $0 }
    }

    static func isAppName(_ name: String) -> Bool {
        name.lowercased().hasSuffix(".app") && name.count > 4 && !name.hasPrefix(".") && !name.contains("/")
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Whether a volume someone else mounted deserves an offer: not a build
    /// script's, and not one Homebrew opened for itself.
    static func deservesOffer(image: String, home: String, temporary: [String]) -> Bool {
        guard image.lowercased().hasSuffix(".dmg") else { return false }
        return !(temporary + ["/tmp", "/private/tmp", "/private/var/folders", "/var/folders", home + "/Library/Caches"])
            .contains { image.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }
}

struct DiskImageProblem: Error, Equatable { let text: String }

/// Opens an image, copies one app out of it and ejects it. Nothing on the
/// image is ever run.
struct DiskImageWorker: Sendable {
    let services: AppToolServices

    enum Contents: Equatable, Sendable { case apps([DiskImageApp]), packages([String]) }

    func open(_ path: String) async -> Result<(DiskImage, Contents), DiskImageProblem> {
        guard path.lowercased().hasSuffix(".dmg"), !SafePath.isFolder(path), let identity = SafePath.identity(path) else {
            return .failure(DiskImageProblem(text: "That isn't a disk image."))
        }
        // An image already open in Finder is used as it is, and left to Finder.
        let known = await services.run(DiskImages.info, nil)
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        if let mount = DiskImages.mounted(known.output).first(where: { URL(fileURLWithPath: $0.image).resolvingSymlinksInPath().path == resolved })?.mountPoints.first {
            return await read(DiskImage(path: path, identity: identity, mountPoint: mount, isOurs: false))
        }
        let attached = await services.run(DiskImages.attach(path), nil)
        guard attached.status == 0, let mount = DiskImages.mountPoint(fromAttach: attached.output) else {
            return .failure(DiskImageProblem(text: "The image didn't open. If it needs a password or shows a licence, open it in Finder."))
        }
        let image = DiskImage(path: path, identity: identity, mountPoint: mount, isOurs: true)
        let result = await read(image)
        if case .failure = result { await eject(image) }
        return result
    }

    func read(_ image: DiskImage) async -> Result<(DiskImage, Contents), DiskImageProblem> {
        var found: [DiskImageApp] = []
        for app in DiskImages.apps(on: image.mountPoint) { found.append(await inspect(app)) }
        if !found.isEmpty { return .success((image, .apps(found))) }
        let packages = DiskImages.packages(on: image.mountPoint)
        if !packages.isEmpty { return .success((image, .packages(packages))) }
        return .failure(DiskImageProblem(text: "There's no app on \(image.name)."))
    }

    private func inspect(_ app: InstalledApp) async -> DiskImageApp {
        let details = await services.run(AppToolCommand("/usr/bin/codesign", ["-dv", "--verbose=3", app.path], timeout: 60), nil)
        guard details.status == 0 else { return DiskImageApp(app: app, signer: nil, fingerprint: Self.program(of: app)) }
        let lines = details.errors.split(whereSeparator: \.isNewline)
        let signer = lines.first { $0.hasPrefix("Authority=") }.map { String($0.dropFirst(10)) }
        let hash = lines.first { $0.hasPrefix("CDHash=") }.map(String.init)
        let check = await services.run(AppToolCommand("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], timeout: 300), nil)
        return DiskImageApp(app: app, signer: signer, isDamaged: check.status != 0, fingerprint: hash ?? Self.program(of: app))
    }

    /// The size and date of an unsigned app's program, which copying keeps.
    private static func program(of app: InstalledApp) -> String {
        guard let name = InstalledApps.info(app.path)?["CFBundleExecutable"] as? String,
              let file = SafePath.status(app.path + "/Contents/MacOS/" + name) else { return "" }
        return "\(file.st_size) \(file.st_mtimespec.tv_sec)"
    }

    /// False when something still uses it.
    @discardableResult
    func eject(_ image: DiskImage) async -> Bool { await services.run(DiskImages.detach(image.mountPoint), nil).status == 0 }

    /// Copies the app next to its destination first, so a copy that fails
    /// halfway never leaves a broken app behind. `replacing` is the version
    /// the person agreed to replace; it goes to the Trash.
    func install(_ item: DiskImageApp, from image: DiskImage, into folder: String, replacing: FileIdentity?) async -> Result<String, DiskImageProblem> {
        let manager = FileManager.default
        guard DiskImages.isAppName(item.app.fileName), services.applicationFolders.contains(folder) else {
            return .failure(DiskImageProblem(text: "That app can't be installed there."))
        }
        if !SafePath.exists(folder) { try? manager.createDirectory(atPath: folder, withIntermediateDirectories: false) }
        let destination = folder + "/" + item.app.fileName
        guard SafePath.isFolder(folder), SafePath.identity(destination) == replacing, !SafePath.isLink(destination) else {
            return .failure(DiskImageProblem(text: "Something changed in the Applications folder. Try again."))
        }
        guard let staging = try? manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                             appropriateFor: URL(fileURLWithPath: destination), create: true) else {
            return .failure(DiskImageProblem(text: "NotchTune can't write to \(folder)."))
        }
        // Our own empty folder, holding at most our own copy.
        defer { try? manager.removeItem(at: staging) }
        let copy = staging.path + "/" + item.app.fileName
        // ditto keeps signatures, links and the quarantine mark.
        let copied = await services.run(AppToolCommand("/usr/bin/ditto", ["--qtn", item.app.path, copy], timeout: 1800), nil)
        guard copied.status == 0, !Task.isCancelled, let app = InstalledApps.read(copy) else {
            return .failure(DiskImageProblem(text: copied.timedOut ? "Copying took too long." : "The app couldn't be copied. Is there enough space?"))
        }
        // Another image can take the place of the one that was checked.
        guard item.matches(await inspect(app)) else {
            return .failure(DiskImageProblem(text: "The app on the image isn't the one that was checked. Open the image again."))
        }
        // Files on a downloaded image don't always carry the mark themselves.
        // Without it macOS would skip its first-launch check.
        let mark = "com.apple.quarantine"
        if SafePath.attribute(mark, of: copy) == nil, let value = SafePath.attribute(mark, of: image.path) {
            let set = value.withUnsafeBytes { setxattr(copy, mark, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
            guard set == 0 else { return .failure(DiskImageProblem(text: "macOS couldn't mark the app as downloaded, so it wasn't installed.")) }
        }
        var trashed: String?
        if replacing != nil {
            guard SafePath.identity(destination) == replacing, let old = try? services.trash(destination) else {
                return .failure(DiskImageProblem(text: "The version you have couldn't be moved to the Trash."))
            }
            trashed = old
        }
        do {
            // Never overwrites: it fails if something is there.
            try manager.moveItem(atPath: copy, toPath: destination)
        } catch {
            if let trashed { try? manager.moveItem(atPath: trashed, toPath: destination) }
            let isBack = replacing == nil || SafePath.exists(destination)
            return .failure(DiskImageProblem(text: isBack ? "macOS didn't allow installing into \(folder)."
                : "Installing failed. Your previous version is in the Trash."))
        }
        return .success(destination)
    }
}

@MainActor
@Observable
final class DiskImageModel {
    enum Phase: Equatable {
        case idle, opening(String), choosing, packages([String]), installing(String), done(String), failed(String)
    }

    struct Question: Equatable {
        let item: DiskImageApp
        /// What's there now, if anything.
        let existing: InstalledApp?
        let identity: FileIdentity?
        var runningPID: pid_t?
    }

    private(set) var phase = Phase.idle
    private(set) var image: DiskImage?
    private(set) var found: [DiskImageApp] = []
    private(set) var imageTrashed = false
    /// Something was using the image, so it couldn't be ejected.
    private(set) var isStillOpen = false
    var question: Question?
    var isConfirmingTrash = false
    var offersOnMount: Bool { didSet { options.set("offersOnMount", offersOnMount); onOfferChange() } }
    var installsForMe: Bool { didSet { options.set("installsForMe", installsForMe) } }
    var trashesImage: Bool { didSet { options.set("trashesImage", trashesImage) } }

    @ObservationIgnored let services: AppToolServices
    @ObservationIgnored private let options: AppToolOptions
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored var onOfferChange: @MainActor () -> Void = {}

    init(services: AppToolServices, options: AppToolOptions) {
        self.services = services
        self.options = options
        offersOnMount = options.bool("offersOnMount", false)
        installsForMe = options.bool("installsForMe", false)
        trashesImage = options.bool("trashesImage", false)
    }

    /// Applications, or the one in the home folder.
    var folder: String { (installsForMe ? services.applicationFolders.last : services.applicationFolders.first) ?? "/Applications" }

    private var isBusy: Bool {
        switch phase {
        case .opening, .installing: true
        case .idle, .choosing, .packages, .done, .failed: false
        }
    }

    func receive(_ paths: [String]) {
        guard !isBusy, let path = paths.first else { return }
        letGo()
        if ["pkg", "mpkg"].contains((path as NSString).pathExtension.lowercased()) {
            // An installer package runs scripts; that stays between you and macOS.
            services.reveal([path])
            phase = .packages([path])
            return
        }
        phase = .opening((path as NSString).lastPathComponent)
        let worker = DiskImageWorker(services: services), previous = work
        work = Task { [weak self] in
            // The window may have closed on one that was still opening.
            await previous?.value
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { await worker.open(path) }.value
            guard let self, !Task.isCancelled else {
                // Closed or turned off meanwhile.
                if case .success(let (image, _)) = result, image.isOurs { await worker.eject(image) }
                return
            }
            show(result)
        }
    }

    private func show(_ result: Result<(DiskImage, DiskImageWorker.Contents), DiskImageProblem>) {
        switch result {
        case .failure(let problem): phase = .failed(problem.text)
        case .success(let (image, .apps(apps))):
            self.image = image
            found = apps
            phase = .choosing
        case .success(let (image, .packages(packages))):
            self.image = image
            services.reveal(packages)
            phase = .packages(packages)
        }
    }

    /// A disk image was opened somewhere else. Answers whether there's
    /// something to offer.
    func offer(volume: String) async -> Bool {
        guard !isBusy, image == nil else { return false }
        let worker = DiskImageWorker(services: services)
        let services = services
        let installed = services.applicationFolders
        let result = await Task.detached(priority: .utility) { () -> (DiskImage, DiskImageWorker.Contents)? in
            let known = await services.run(DiskImages.info, nil)
            let matches = DiskImages.mounted(known.output).filter { $0.mountPoints.contains(volume) }
            guard matches.count == 1, DiskImages.deservesOffer(image: matches[0].image, home: services.home, temporary: [NSTemporaryDirectory()])
            else { return nil }
            let apps = DiskImages.apps(on: volume)
            guard apps.count == 1, !installed.contains(where: { folder in
                let there = InstalledApps.read(folder + "/" + apps[0].fileName)
                return there?.bundleID == apps[0].bundleID && there?.version == apps[0].version && there?.build == apps[0].build
            }) else { return nil }
            let image = DiskImage(path: matches[0].image, identity: SafePath.identity(matches[0].image), mountPoint: volume, isOurs: false)
            return try? await worker.read(image).get()
        }.value
        guard let result, !isBusy, image == nil else { return false }
        show(.success(result))
        return true
    }

    /// What installing would do, to confirm.
    func ask(_ item: DiskImageApp) {
        guard phase == .choosing else { return }
        let destination = folder + "/" + item.app.fileName
        guard SafePath.exists(destination) else {
            question = Question(item: item, existing: nil, identity: nil)
            return
        }
        guard let existing = InstalledApps.read(destination), existing.bundleID == item.app.bundleID, !SafePath.isLink(destination),
              !ProtectedApps.isProtected(existing.bundleID) else {
            stop(with: "There's already something else called \(item.app.fileName) in \(folder). Move it away first.")
            return
        }
        question = Question(item: item, existing: existing, identity: SafePath.identity(destination), runningPID: running(destination))
    }

    private func running(_ path: String) -> pid_t? { services.runningApps().first { $0.path == path }?.pid }

    func quitExisting() {
        guard let pid = question?.runningPID else { return }
        services.quitApp(pid)
        Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, let question, let path = question.existing?.path else { return }
                self.question?.runningPID = running(path)
                if self.question?.runningPID == nil { return }
            }
        }
    }

    func confirmInstall() {
        guard let question, let image, phase == .choosing else { return }
        if let path = question.existing?.path, let pid = running(path) {
            self.question?.runningPID = pid
            return
        }
        self.question = nil
        phase = .installing(question.item.app.name)
        let worker = DiskImageWorker(services: services)
        let folder = folder
        work = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                await worker.install(question.item, from: image, into: folder, replacing: question.identity)
            }.value
            // Done with it either way. One you opened yourself is ejected
            // only when it has served its purpose.
            var isEjected = true
            if image.isOurs || (try? result.get()) != nil { isEjected = await worker.eject(image) }
            guard let self else { return }
            isStillOpen = !isEjected
            switch result {
            case .success(let path):
                phase = .done(path)
                if trashesImage { trashImage() }
            case .failure(let problem):
                if isEjected { self.image = nil }
                phase = .failed(problem.text)
            }
        }
    }

    /// Once whatever was using it has let go.
    func ejectAgain() {
        guard case .done = phase, isStillOpen, let image else { return }
        let worker = DiskImageWorker(services: services)
        Task { [weak self] in
            let isEjected = await Task.detached(priority: .userInitiated) { await worker.eject(image) }.value
            guard isEjected, let self, self.image == image, case .done = phase else { return }
            isStillOpen = false
            if trashesImage { trashImage() }
        }
    }

    /// Only the file that was opened, not whatever now has its name.
    func trashImage() {
        isConfirmingTrash = false
        guard case .done = phase, !isStillOpen, let image, let identity = image.identity, SafePath.identity(image.path) == identity,
              image.path.lowercased().hasSuffix(".dmg") else { return }
        let services = services
        Task { [weak self] in
            let isGone = await Task.detached(priority: .utility) { (try? services.trash(image.path)) != nil }.value
            self?.imageTrashed = isGone
        }
    }

    private func stop(with problem: String) {
        letGo()
        phase = .failed(problem)
    }

    /// What we opened and nothing ejects yet.
    private var opened: DiskImage? {
        switch phase {
        case .choosing, .packages: image.flatMap { $0.isOurs ? $0 : nil }
        case .done, .failed: image.flatMap { $0.isOurs && isStillOpen ? $0 : nil }
        case .idle, .opening, .installing: nil
        }
    }

    /// While NotchTune quits: Finder doesn't show what we opened, so it would
    /// stay until the next restart. Never waits for long.
    func ejectNow() {
        guard let image = opened else { return }
        self.image = nil
        let worker = DiskImageWorker(services: services), done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await worker.eject(image)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 3)
    }

    /// Ejects what we opened and forgets it.
    private func letGo() {
        if let image = opened {
            let worker = DiskImageWorker(services: services)
            Task.detached(priority: .utility) { await worker.eject(image) }
        }
        image = nil
        found = []
        question = nil
        imageTrashed = false
        isStillOpen = false
        isConfirmingTrash = false
    }

    func startOver() {
        guard !isBusy else { return }
        letGo()
        phase = .idle
    }

    /// The window closed. A copy in progress finishes; it's never left half done.
    func rest() {
        if case .installing = phase { return }
        work?.cancel()
        letGo()
        phase = .idle
    }
}
