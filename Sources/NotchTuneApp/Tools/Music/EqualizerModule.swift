import IOKit.ps
import Observation
import SwiftUI

/// What the equalizer needs from macOS, replaceable in tests.
struct EqualizerSystem {
    var isSupported: Bool
    /// Asks nothing of the user.
    var access: @Sendable () async -> EqualizerAccess
    /// Shows macOS's own prompt. Only ever from a click.
    var request: @Sendable () async -> EqualizerAccess
    var makeSource: @MainActor (MusicPlayerKind, _ bandCount: Int) -> (any SpectrumSource)?
    /// On battery, or in Low Power Mode.
    var isSavingEnergy: @MainActor () -> Bool
    var watchEnergy: @MainActor (@escaping @MainActor () -> Void) -> MusicToolsCancel

    @MainActor static var live: EqualizerSystem {
        var isSupported = false
        if #available(macOS 14.4, *) { isSupported = true }
        // Harness runs and unit tests have a pretend player to go with it.
        let isPretend = MusicHarnessOverride.current != nil
        return EqualizerSystem(
            isSupported: isSupported,
            access: { isPretend ? .notAsked : EqualizerPrivacy.access() },
            request: { isPretend ? .notAsked : await EqualizerPrivacy.request() },
            makeSource: { player, bandCount in
                guard !isPretend, #available(macOS 14.4, *) else { return nil }
                return EqualizerTap(bundleID: player.bundleID, bandCount: bandCount)
            },
            isSavingEnergy: { EqualizerEnergy.isSaving },
            watchEnergy: { EqualizerEnergy.watch($0) }
        )
    }
}

/// System Audio Recording has no public call to check it, and a tap made
/// without it just hears silence. These are what System Settings' own list
/// answers to; where they're missing, sound itself is the proof.
enum EqualizerPrivacy {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static func function(_ name: String) -> UnsafeMutableRawPointer? {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW) else { return nil }
        return dlsym(handle, name)
    }

    private static var service: CFString { "kTCCServiceAudioCapture" as CFString }

    static func access() -> EqualizerAccess {
        guard let symbol = function("TCCAccessPreflight") else { return .unknown }
        return switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: .granted
        case 1: .denied
        case 2: .notAsked
        default: .unknown
        }
    }

    static func request() async -> EqualizerAccess {
        guard let symbol = function("TCCAccessRequest") else { return .unknown }
        return await withCheckedContinuation { continuation in
            unsafeBitCast(symbol, to: Request.self)(service, nil) { continuation.resume(returning: $0 ? .granted : .denied) }
        }
    }
}

@MainActor
enum EqualizerEnergy {
    static var isSaving: Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return true }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSBatteryPowerValue
    }

    private final class Handler {
        let run: @MainActor () -> Void
        init(_ run: @escaping @MainActor () -> Void) { self.run = run }
    }

    /// Two notices, sent only when the charger or Low Power Mode changes.
    static func watch(_ onChange: @escaping @MainActor () -> Void) -> MusicToolsCancel {
        let observer = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated(onChange) }

        let handler = Unmanaged.passRetained(Handler(onChange))
        let source = IOPSCreateLimitedPowerNotification({ context in
            guard let context else { return }
            MainActor.assumeIsolated { Unmanaged<Handler>.fromOpaque(context).takeUnretainedValue().run() }
        }, handler.toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
        return {
            NotificationCenter.default.removeObserver(observer)
            if let source { CFRunLoopSourceInvalidate(source) }
            handler.release()
        }
    }
}

/// Bars that move with the player's sound, in the Music tab and in the
/// closed notch's music pill.
///
/// It listens only while music plays and bars are on screen, and lets go of
/// the sound as soon as either ends. While it's on with nothing to show it
/// has no timer, no tap and follows nothing.
@MainActor
@Observable
final class EqualizerModule: ToolModule {
    enum Display: Equatable { case hidden, bars, needsAccess, denied, silent }

    let id = ToolFeatureID.equalizer
    private(set) var isStarted = false
    /// Nil until first read.
    private(set) var access: EqualizerAccess?
    /// A tap is open.
    private(set) var isListening = false
    /// The track that played without a sound reaching this Mac.
    private(set) var silentTrack: MusicToolsTrack?
    private(set) var isSavingEnergy = false
    var options: EqualizerOptions {
        didSet {
            guard options != oldValue else { return }
            options.save(to: context.defaults)
            refreshSource()
        }
    }

    /// Whether the closed notch's music pill can draw the bars.
    let offersClosedBars: Bool

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let player: any MusicToolsPlayer
    @ObservationIgnored private let system: EqualizerSystem
    @ObservationIgnored private let clock: MusicToolsClock
    @ObservationIgnored private let screen: MusicToolsScreen
    @ObservationIgnored private let follower = MusicToolsFollower()
    @ObservationIgnored private var showing: Set<ObjectIdentifier> = []
    @ObservationIgnored private var source: (any SpectrumSource)?
    @ObservationIgnored private var sourceKey: SourceKey?
    @ObservationIgnored private var cancelCheck: MusicToolsCancel?
    @ObservationIgnored private var stopWatchingEnergy: MusicToolsCancel?
    @ObservationIgnored private var isAsking = false

    private struct SourceKey: Equatable {
        var player: MusicPlayerKind
        var bandCount: Int
    }

    /// A tap that has heard nothing by now won't.
    static let silenceAfter: TimeInterval = 8
    /// Set by a click where macOS can't say whether it allows listening.
    static let confirmedKey = EqualizerOptions.key("confirmed")

    init(
        context: ToolContext, player: any MusicToolsPlayer, system: EqualizerSystem? = nil,
        clock: MusicToolsClock = .live, screen: MusicToolsScreen = MusicToolsScreen(),
        offersClosedBars: Bool = MusicTools.closedNotchIsWired
    ) {
        self.context = context
        self.player = player
        self.system = system ?? .live
        self.clock = clock
        self.screen = screen
        self.offersClosedBars = offersClosedBars
        options = EqualizerOptions(context.defaults)
    }

    var unavailableReason: String? { system.isSupported ? nil : "Needs macOS 14.4 or later" }

    // MARK: Lifecycle

    func start() {
        guard !isStarted, system.isSupported else { return }
        isStarted = true
        screen.start { [weak self] in self?.watch() }
        // The pill shows its usual bars until this says otherwise.
        if offersClosedBars, options.usesClosedNotch { readAccess() }
        watch()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        screen.stop()
        watch()
        access = nil
        silentTrack = nil
    }

    /// Bars came on or went off screen.
    func setShowing(_ view: ObjectIdentifier, _ isShowing: Bool) {
        guard isShowing ? showing.insert(view).inserted : showing.remove(view) != nil else { return }
        watch()
    }

    // MARK: Listening

    private var isWatched: Bool { isStarted && !showing.isEmpty && screen.isAwake }

    private func watch() {
        guard isWatched else {
            follower.stop()
            stopWatchingEnergy?()
            stopWatchingEnergy = nil
            return refreshSource()
        }
        if stopWatchingEnergy == nil {
            isSavingEnergy = system.isSavingEnergy()
            stopWatchingEnergy = system.watchEnergy { [weak self] in
                guard let self else { return }
                self.isSavingEnergy = self.system.isSavingEnergy()
            }
        }
        guard !follower.isFollowing else { return refreshSource() }
        follower.start { [player] in
            (player.track, player.isPlaying)
        } apply: { [weak self] _ in
            self?.refreshSource()
        }
    }

    private var mayListen: Bool {
        access == .granted || (access == .unknown && context.defaults.bool(forKey: Self.confirmedKey))
    }

    private var wanted: SourceKey? {
        guard isWatched, mayListen, player.isPlaying, let track = player.track, silentTrack != track else { return nil }
        return SourceKey(player: track.player, bandCount: options.barCount)
    }

    private func refreshSource() {
        let wanted = wanted
        guard wanted != sourceKey else { return }
        cancelCheck?()
        cancelCheck = nil
        source?.stop()
        source = nil
        sourceKey = nil
        if let wanted, let made = system.makeSource(wanted.player, wanted.bandCount) {
            source = made
            sourceKey = wanted
            made.start()
            cancelCheck = clock.after(Self.silenceAfter) { [weak self] in self?.checkForSound() }
        }
        if isListening != (source != nil) { isListening = source != nil }
    }

    /// Playing, but not here: on a speaker or another device through the
    /// player itself, or access was taken away. Gives up until the next track.
    private func checkForSound() {
        cancelCheck = nil
        guard let source, !source.hasHeard else { return }
        silentTrack = player.track
        refreshSource()
    }

    func tryAgain() {
        silentTrack = nil
        readAccess()
        refreshSource()
    }

    /// The latest levels, for a view's next frame.
    func read(into output: inout [Float]) -> UInt64 {
        guard let source else { return 0 }
        return output.withUnsafeMutableBufferPointer { source.read(into: $0) }
    }

    var bandCount: Int { options.barCount }
    var framesPerSecond: Int {
        options.savesBattery && isSavingEnergy ? EqualizerOptions.batteryFramesPerSecond : EqualizerOptions.framesPerSecond
    }

    // MARK: Permission

    /// Looks the answer up, never asks for it.
    func readAccess() {
        guard isStarted, !isAsking else { return }
        Task { [weak self, system] in
            let answer = await system.access()
            guard let self, self.isStarted, !self.isAsking else { return }
            if self.access != answer { self.access = answer }
            self.refreshSource()
        }
    }

    /// From a click only: macOS asks here.
    func askForAccess() {
        guard isStarted, !isAsking, context.ensurePermissions(for: id) else { return }
        guard access != .unknown else {
            context.defaults.set(true, forKey: Self.confirmedKey)
            silentTrack = nil
            return refreshSource()
        }
        isAsking = true
        Task { [weak self, system] in
            let answer = await system.request()
            guard let self else { return }
            self.isAsking = false
            guard self.isStarted else { return }
            self.access = answer
            self.refreshSource()
        }
    }

    func openPermissionSettings() { context.permissions.openSettings(.audioCapture) }

    // MARK: What shows

    var display: Display {
        guard let track = player.track else { return .hidden }
        switch access {
        case .notAsked: return .needsAccess
        case .denied: return .denied
        case .unknown where !mayListen: return .needsAccess
        default: return silentTrack == track ? .silent : .bars
        }
    }

    var playerName: String { player.track?.player.displayName ?? "your music player" }
    var artworkColor: NSColor? { player.artworkColor }
    var barColor: NSColor { options.tint.color(artwork: player.artworkColor) }

    /// Live bars in place of the music pill's drawn ones; nil when those
    /// should stay.
    func closedBars(isPlaying: Bool, color: NSColor, barWidth: CGFloat = 2.2, bars: Int = 4) -> AnyView? {
        guard offersClosedBars, isStarted, options.usesClosedNotch, mayListen, silentTrack == nil || silentTrack != player.track
        else { return nil }
        return AnyView(EqualizerBars(module: self, isActive: isPlaying, count: bars, color: color, barWidth: barWidth)
            .accessibilityHidden(true))
    }

    func notchSection(isLive: Bool) -> AnyView? {
        display == .hidden ? nil : AnyView(EqualizerSection(module: self, isLive: isLive))
    }

    var settingsView: AnyView? { AnyView(EqualizerSettings(module: self)) }
}
