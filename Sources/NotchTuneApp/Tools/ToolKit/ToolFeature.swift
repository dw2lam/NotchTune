import Foundation

/// Where a feature shows up in the notch.
extension ToolFeatureID {
    /// A feature's macOS notifications are named `notchtune.<feature>.…`, so
    /// a click on one can open that feature's home.
    var notificationPrefix: String { "notchtune.\(rawValue)." }

    static func feature(forNotification identifier: String) -> ToolFeatureID? {
        // A reminder set in Myspace, before the Shelf took it over.
        if identifier.hasPrefix(NoteAlerts.formerPrefix) { return .notes }
        return allCases.first { identifier.hasPrefix($0.notificationPrefix) }
    }
}

enum ToolHome: String, CaseIterable, Sendable {
    /// The Tools tab: a section, or a tile in its launcher grid.
    case tools
    /// The Shelf tab.
    case shelf
    /// A section of an existing tab.
    case agents, music, audio
    /// Works away from the notch (shortcuts, windows, mouse…). May still put
    /// a tile in the Tools tab.
    case background

    /// The notch tab the feature's section lives in.
    var islandTab: IslandTab? {
        switch self {
        case .tools: .tools
        case .shelf: .shelf
        case .agents: .agents
        case .music: .music
        case .audio: .gadgets
        case .background: nil
        }
    }
}

/// Every optional feature. Each is off until turned on in Settings ›
/// Features (a few cost nothing until used and start on). An off feature
/// runs nothing: no timers, event taps, observers or permission requests.
enum ToolFeatureID: String, CaseIterable, Identifiable, Sendable {
    // Everyday
    case timers, keepAwake, quickToggles, quitApps, cleaningMode, commandBar, radialMenu, quickPanel
    // Clipboard & Files
    case notes, clipboardHistory, clipboardAutoClear, plainPaste, cleanURL, fileShelf, downloads, snippets, finderShortcuts
    // Agents
    case agentUsage
    // Music & Sound
    case volumeMixer, outputSwitcher, micTools, musicBlocker, lyrics, equalizer
    // Windows & Dock
    case windowLayout, appSwitcher, dockPreview, dockClicks, maximizeWindows, spacesOrder, quitOnClose, quitProtection
    case focusFollowsMouse
    // Mouse & Keyboard
    case smoothScroll, linearScroll, scrollDirection, sidewaysScroll, pointerAcceleration, sideButtons, mouseButtons
    case middleClick, clickFilter, keyDebounce, superKey
    // Capture & Media
    case screenshot, screenRecording, textRecognition, colorPicker, mediaTools
    // Apps & Cleanup
    case appUpdates, cleaner, uninstaller, homebrew, portManager, diskImageInstaller, messagingDownloads
    // System & Displays
    case displays, extraBrightness, bluetoothSleep, systemAlerts, menuBarReadouts, notificationFeed

    var id: String { rawValue }

    struct Info: Sendable {
        let title: String
        let summary: String
        let symbol: String
        let home: ToolHome
        var permissions: [PermissionKind] = []
        /// Ones it works without, and what each adds ("window pictures").
        var optionalPermissions: [PermissionKind: String] = [:]
        var defaultOn = false
    }

    /// The prefix of every option the feature saves.
    var defaultsPrefix: String { "tools.\(rawValue)." }

    var title: String { info.title }
    var home: ToolHome { info.home }
    var permissions: [PermissionKind] { info.permissions }
    var optionalPermissions: [PermissionKind: String] { info.optionalPermissions }
    /// Uses something its module may look up as it starts.
    var looksUpPermissions: Bool {
        !Set(permissions).union(optionalPermissions.keys).isSubset(of: [.notifications, .automation])
    }

    /// Does nothing until Accessibility is allowed for every app, not only
    /// for chosen ones: it stands between all of them and the keys, clicks
    /// or scrolling.
    var needsAllApps: Bool {
        switch self {
        case .cleaningMode, .musicBlocker,
             .smoothScroll, .linearScroll, .scrollDirection, .sidewaysScroll, .sideButtons, .mouseButtons,
             .middleClick, .clickFilter, .keyDebounce, .superKey:
            true
        default:
            false
        }
    }

    /// The same, for what an optional permission adds to it.
    var extrasNeedAllApps: Bool { self == .displays }

    var info: Info {
        switch self {
        case .timers:
            Info(title: "Timers", summary: "Countdowns in the notch, with an alert when time's up.",
                 symbol: "timer", home: .tools, permissions: [.notifications], defaultOn: true)
        case .keepAwake:
            Info(title: "Keep Awake", summary: "Keep your Mac awake for a while, or while an app, agent, power or display is there.",
                 symbol: "cup.and.saucer", home: .tools, defaultOn: true)
        case .quickToggles:
            Info(title: "Quick Toggles", summary: "Dark mode, desktop icons, eject disks, empty Trash, lock and more.",
                 symbol: "switch.2", home: .tools, permissions: [.automation], defaultOn: true)
        case .quitApps:
            Info(title: "Quit Apps", summary: "See every open app and quit them one by one, or all at once.",
                 symbol: "xmark.app", home: .tools)
        case .cleaningMode:
            Info(title: "Cleaning Mode", summary: "Lock the keyboard while you wipe it down.",
                 symbol: "bubbles.and.sparkles", home: .background, permissions: [.accessibility])
        case .commandBar:
            Info(title: "Command Bar", summary: "Find apps, windows and files, calculate, convert and run scripts from one field.",
                 symbol: "command", home: .background,
                 optionalPermissions: [.accessibility: "open windows and typing emoji"])
        case .radialMenu:
            Info(title: "Radial Menu", summary: "A wheel of apps, files and tools around the pointer.",
                 symbol: "circle.hexagongrid", home: .background,
                 optionalPermissions: [.accessibility: "mouse buttons and media keys"])
        case .quickPanel:
            Info(title: "Quick Panel", summary: "A floating palette of your favorite tools.",
                 symbol: "square.grid.3x2", home: .tools)

        case .notes:
            Info(title: "Notes", summary: "Jot things down, and set reminders that alert you on time.",
                 symbol: "note.text", home: .shelf, permissions: [.notifications], defaultOn: true)
        case .clipboardHistory:
            Info(title: "Clipboard History", summary: "Search, pin and paste what you've copied. Stays on this Mac.",
                 symbol: "doc.on.clipboard", home: .shelf, permissions: [.accessibility])
        case .clipboardAutoClear:
            Info(title: "Clear Clipboard", summary: "Empty the clipboard after a delay, or on sleep or lock.",
                 symbol: "clock.badge.xmark", home: .background)
        case .plainPaste:
            Info(title: "Paste as Plain Text", summary: "Paste without formatting. What you copied stays as it was.",
                 symbol: "textformat", home: .background, permissions: [.accessibility])
        case .cleanURL:
            Info(title: "Clean Links", summary: "Remove tracking parameters from links you copy.",
                 symbol: "link", home: .background)
        case .fileShelf:
            Info(title: "File Shelf", summary: "Drop files, text and links on the notch, then drag them out later.",
                 symbol: "tray.and.arrow.down", home: .shelf, defaultOn: true)
        case .downloads:
            Info(title: "Downloads", summary: "Follow downloads in progress and open them when they finish.",
                 symbol: "arrow.down.circle", home: .shelf)
        case .snippets:
            Info(title: "Text Snippets", summary: "Type a short trigger, get the full text.",
                 symbol: "text.badge.plus", home: .shelf, permissions: [.accessibility])
        case .finderShortcuts:
            Info(title: "Finder Shortcuts", summary: "Cut and paste files, rename with F2, paste images as files.",
                 symbol: "folder", home: .background, permissions: [.accessibility, .automation])

        case .agentUsage:
            Info(title: "Usage & Limits", summary: "Force click the numbers in the notch for plan limits, tokens and their API value.",
                 symbol: "gauge.with.dots.needle.50percent", home: .agents, defaultOn: true)

        case .volumeMixer:
            Info(title: "Volume Mixer", summary: "A volume and an output for every app, past 100% if you like.",
                 symbol: "slider.vertical.3", home: .audio, permissions: [.audioCapture])
        case .outputSwitcher:
            Info(title: "Output Switcher", summary: "Change speakers with a shortcut, and turn down when headphones leave.",
                 symbol: "hifispeaker", home: .audio)
        case .micTools:
            Info(title: "Microphone", summary: "Pick a preferred input, set its level, and mute every mic at once.",
                 symbol: "mic", home: .audio)
        case .musicBlocker:
            Info(title: "Music App Blocker", summary: "Stop Music from opening when you press Play.",
                 symbol: "nosign", home: .background, permissions: [.accessibility])
        case .lyrics:
            Info(title: "Lyrics", summary: "Synced lyrics for the playing track, looked up on LRCLIB.",
                 symbol: "quote.bubble", home: .music)
        case .equalizer:
            Info(title: "Live Equalizer", summary: "Bars that move with what's playing.",
                 symbol: "waveform", home: .music, permissions: [.audioCapture])

        case .windowLayout:
            Info(title: "Window Layout", summary: "Snap windows with shortcuts, screen edges or a modifier-drag.",
                 symbol: "rectangle.split.2x2", home: .background, permissions: [.accessibility])
        case .appSwitcher:
            Info(title: "App Switcher", summary: "Switch between windows, with previews and search.",
                 symbol: "rectangle.on.rectangle", home: .background,
                 permissions: [.accessibility], optionalPermissions: [.screenRecording: "window pictures"])
        case .dockPreview:
            Info(title: "Dock Preview", summary: "Hover a Dock icon to see and pick its windows.",
                 symbol: "dock.rectangle", home: .background,
                 permissions: [.accessibility], optionalPermissions: [.screenRecording: "window pictures"])
        case .dockClicks:
            Info(title: "Dock Clicks", summary: "Click an active app's Dock icon to minimize, hide or cycle windows.",
                 symbol: "cursorarrow.click", home: .background, permissions: [.accessibility])
        case .maximizeWindows:
            Info(title: "Maximize Windows", summary: "The green button fills the screen without a new Space.",
                 symbol: "arrow.up.left.and.arrow.down.right", home: .background,
                 permissions: [.accessibility])
        case .spacesOrder:
            Info(title: "Fixed Space Order", summary: "Keep Spaces in the order you set.",
                 symbol: "squares.leading.rectangle", home: .background)
        case .quitOnClose:
            Info(title: "Quit on Close", summary: "Quit chosen apps when their last window closes.",
                 symbol: "xmark.rectangle", home: .background, permissions: [.accessibility])
        case .quitProtection:
            Info(title: "Quit Protection", summary: "Hold or double-press ⌘Q and ⌘W, so a slip doesn't quit.",
                 symbol: "shield", home: .background, permissions: [.accessibility])
        case .focusFollowsMouse:
            Info(title: "Focus Follows Mouse", summary: "Bring the window under the pointer forward after a pause.",
                 symbol: "cursorarrow.rays", home: .background, permissions: [.accessibility])

        case .smoothScroll:
            Info(title: "Smooth Scrolling", summary: "A fluid glide for your mouse wheel.",
                 symbol: "scroll", home: .background, permissions: [.accessibility])
        case .linearScroll:
            Info(title: "Linear Scrolling", summary: "Every wheel notch scrolls the same number of lines.",
                 symbol: "line.3.horizontal", home: .background, permissions: [.accessibility])
        case .scrollDirection:
            Info(title: "Scroll Direction", summary: "Reverse the mouse wheel without touching the trackpad.",
                 symbol: "arrow.up.arrow.down", home: .background, permissions: [.accessibility])
        case .sidewaysScroll:
            Info(title: "Sideways Scrolling", summary: "Hold a key to scroll sideways with the wheel.",
                 symbol: "arrow.left.arrow.right", home: .background, permissions: [.accessibility])
        case .pointerAcceleration:
            Info(title: "Pointer Acceleration", summary: "Turn off mouse acceleration. Your setting comes back when this is off.",
                 symbol: "cursorarrow.motionlines", home: .background)
        case .sideButtons:
            Info(title: "Side Buttons", summary: "Mouse Back and Forward in Finder, browsers and more.",
                 symbol: "arrow.left.arrow.right.square", home: .background,
                 permissions: [.accessibility])
        case .mouseButtons:
            Info(title: "Mouse Button Shortcuts", summary: "Give extra buttons a shortcut or a drag gesture.",
                 symbol: "computermouse", home: .background, permissions: [.accessibility])
        case .middleClick:
            Info(title: "Middle Click", summary: "Press the trackpad with three fingers to middle-click.",
                 symbol: "hand.tap", home: .background, permissions: [.accessibility])
        case .clickFilter:
            Info(title: "Extra Click Filter", summary: "Ignore double clicks from a worn mouse button.",
                 symbol: "cursorarrow.click.badge.clock", home: .background,
                 permissions: [.accessibility])
        case .keyDebounce:
            Info(title: "Key Debounce", summary: "Ignore repeated letters from a worn keyboard.",
                 symbol: "keyboard", home: .background, permissions: [.accessibility])
        case .superKey:
            Info(title: "Super Key", summary: "Turn Caps Lock into a shortcut key, with its own tap action.",
                 symbol: "capslock", home: .background, permissions: [.accessibility])

        case .screenshot:
            Info(title: "Screenshot", summary: "Capture an area, window or screen, then annotate, redact and share.",
                 symbol: "camera.viewfinder", home: .background, permissions: [.screenRecording])
        case .screenRecording:
            Info(title: "Screen Recording", summary: "Record with system audio and mic, then trim and export video or GIF.",
                 symbol: "record.circle", home: .background,
                 permissions: [.screenRecording], optionalPermissions: [.microphone: "your voice"])
        case .textRecognition:
            Info(title: "Copy Text from Screen", summary: "Read text or a QR code from any part of the screen, offline.",
                 symbol: "text.viewfinder", home: .background, permissions: [.screenRecording])
        case .colorPicker:
            Info(title: "Color Picker", summary: "Copy any color on screen as HEX, RGB, HSL or SwiftUI.",
                 symbol: "eyedropper", home: .tools)
        case .mediaTools:
            Info(title: "Media Tools", summary: "Compress video, convert images, add watermarks and make GIFs.",
                 symbol: "photo.stack", home: .background)

        case .appUpdates:
            Info(title: "App Updates", summary: "Check your apps for updates in one list.",
                 symbol: "arrow.triangle.2.circlepath", home: .background)
        case .cleaner:
            Info(title: "Cleaner", summary: "Review caches, logs and leftovers, then move them to the Trash.",
                 symbol: "sparkles", home: .background,
                 optionalPermissions: [.fullDiskAccess: "the size of the Trash"])
        case .uninstaller:
            Info(title: "Uninstaller", summary: "Remove an app along with the files it left behind.",
                 symbol: "trash", home: .background,
                 optionalPermissions: [.fullDiskAccess: "files of sandboxed apps"])
        case .homebrew:
            Info(title: "Homebrew", summary: "Search, install and remove packages without a terminal.",
                 symbol: "mug", home: .background)
        case .portManager:
            Info(title: "Ports", summary: "See what's listening on a port, and stop it.",
                 symbol: "network", home: .tools)
        case .diskImageInstaller:
            Info(title: "Disk Image Installer", summary: "Install the app from a disk image and eject it.",
                 symbol: "opticaldiscdrive", home: .background)
        case .messagingDownloads:
            Info(title: "Messaging Downloads", summary: "Review and clear out files saved by chat apps.",
                 symbol: "tray.2", home: .background)

        case .displays:
            Info(title: "Displays", summary: "Brightness and volume for every monitor, on your keyboard's own keys and shown in the notch.",
                 symbol: "display.2", home: .tools, optionalPermissions: [.accessibility: "the brightness and volume keys"])
        case .extraBrightness:
            Info(title: "Extra Brightness", summary: "Go past normal maximum brightness on an XDR display.",
                 symbol: "sun.max", home: .background)
        case .bluetoothSleep:
            Info(title: "Bluetooth on Sleep", summary: "Turn Bluetooth off while your Mac sleeps, back on when it wakes.",
                 symbol: "moon.zzz", home: .background, permissions: [.bluetooth])
        case .systemAlerts:
            Info(title: "System Alerts", summary: "Your charger's wattage, a low battery, a full disk, high CPU and heat, shown in the notch.",
                 symbol: "exclamationmark.triangle", home: .background)
        case .menuBarReadouts:
            Info(title: "Menu Bar Readouts", summary: "Put the readings you choose in the menu bar.",
                 symbol: "menubar.rectangle", home: .background)
        case .notificationFeed:
            Info(title: "Notifications", summary: "Recent macOS notifications in the Shelf.",
                 symbol: "bell.badge", home: .shelf, permissions: [.fullDiskAccess])
        }
    }
}
