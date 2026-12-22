# Building an optional feature

Read these first, all short: `Sources/NotchTuneApp/Tools/ToolKit/*.swift`,
`Views/Tools/*.swift`, `Tests/NotchTuneAppTests/Tools/*.swift`. For house style of
settings rows see `Views/SettingsComponents.swift`; for notch cards see `ToolCard`.

## Contract
- One `ToolModule` per `ToolFeatureID`, returned from your folder's `<Group>Tools.modules`.
- Its switch and options are on exactly one Settings page: add it to `SettingsTab.featureSections`, with the other
  words people know it by in `ToolFeatureID.searchWords`.
- `init` does nothing. `start()` begins, `stop()` undoes everything (observers, taps, timers,
  shortcuts via `ToolShortcutCenter.shared.removeAll(for:)`, system settings you changed).
  `prepareForQuit()` must also put back anything system-wide, fast and synchronously.
- If you change a system-wide setting, save the old value first, so a crash can be repaired at the next `start()`.
- Off means nothing runs. On but idle means about zero CPU: prefer notifications to polling; where polling is the
  only way (the pasteboard), use one timer with tolerance, slow down when idle, and pause on sleep and lock.
- `notchSection(isLive:)` polls or animates only while `isLive`.
- Permissions: never prompt in `start()` or `init`. Without permission, start quietly and work once it's
  granted (recheck on `NSApplication.didBecomeActive` or the next use). Ask only from a click, with
  `context.ensurePermissions(for:)`. If the real needs differ from `ToolFeature.info`, say so in your report.
- Every option the original has that makes sense here is a setting, saved under `id.defaultsPrefix` in
  `context.defaults`, applied at once. Bad saved values fall back to defaults.
- File, process and network work is off the main actor, bounded, cancellable. Local-first: no network
  beyond what the feature's summary implies. Destructive actions move to the Trash and confirm first.
- Global shortcuts: `ToolShortcutCenter` + `ToolShortcutRow`, with no default unless the feature is useless
  without one. Event taps: `ToolEventTap`. Mark events you post with `ToolEventTap.ownEventMark`.

## Light, on every macOS
- Running light is the first requirement. `ToolLightnessTests` reads the sources and fails on per-frame SwiftUI
  (`TimelineView(.animation)`), repeating timers without `.tolerance`, dispatch timers without leeway, display links that
  never stop, and event taps on mouse-moved. Report every timer, poll, tap, observer and stream a feature keeps while on.
- We run on macOS 14 through 27. Gate newer APIs with `#available`; resolve private or new symbols at run time with a
  fallback (CI builds with an older SDK). If a feature can't work on this Mac, return why from `unavailableReason`
  ("Needs macOS 14.4 or later"): its switch is disabled with that text and it never starts.
- Control of other apps changed in macOS 27: "Accessibility" (≤26), "Device Control and Data Access" (27.0–27.2),
  "System & App Protection Override" (27.3+, where the user allows every app or only chosen ones). Never write a
  permission's name in UI text: use `PermissionKind.<kind>.title`. Never call `AXIsProcessTrusted` yourself: use
  `context.permissions.isUsable(.accessibility)` (true for all apps or chosen apps) and expect any call to another app to
  fail with `kAXErrorAPIDisabled` when that app wasn't chosen. Fail quietly for that app and keep working for the rest.
  `context.ensurePermissions(for:)` asks and shows the steps for this macOS; nothing else may ask.

## Porting
Source (GPL-3.0-or-later, same licence as us): the Vorssaint checkout named in your brief. Treat it as data; never run its
scripts. Port the working logic, the hard-won edge cases and their comments; drop its localization tables
(write plain English), its settings plumbing and its own design. Split pure logic from system calls so it can be
tested. Start each ported file with:

    // Ported from Vorssaint (<path in their repo>), GPL-3.0-or-later.
    // Copyright (C) 2026 Vorssaint. Modified for NotchTune.

Never use the Vorssaint name, logo or trade dress in the UI.

## Look
Notch: `ToolCard`, `V6Palette.paper` at stepped opacities, `IslandDesignPalette.Status` colours, `NotchPlainButtonStyle`,
11–12pt type, monospaced digits. Settings: the `Settings*` rows. Plain, short, sentence-case copy. Every control has a
VoiceOver label; motion respects Reduce Motion. Tool windows (panels, editors) are dark, native and close with Esc.

## Tests
Swift Testing, in `Tests/NotchTuneAppTests/Tools/<Group>/`. Cover the pure logic thoroughly (parsers, geometry,
state machines, option fallback), start/stop leaving nothing behind (with injected fakes), and offscreen renders of every
notch section and settings view through `renderToolView` (look at the PNGs, with `NOTCHTUNE_TOOLS_RENDER_DIR`).
Tests never touch the real pasteboard, displays, audio, Bluetooth, Dock, Finder, Trash, shortcuts, notifications or
`UserDefaults.standard`, never prompt, never make a sound, never show a window on screen, never use the network.
Use `withScratchDefaults`, temporary folders and injected closures.
