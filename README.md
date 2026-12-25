# NotchTune
<img width="1024" height="1024" alt="app-icon-v6" src="https://github.com/user-attachments/assets/593c9462-70fb-44d1-9967-e8ad9aeef3b1" />

Monitor your agents and music all in one place.

**NotchTune** is a native macOS companion that turns your Mac's notch, or a compact top bar on external displays, into a live control surface for music and terminal-native AI agents. It combines playback controls, agent monitoring, approvals, questions, and session jump-back in one lightweight local app.

## Highlights

- **Dynamic notch switching**: NotchTune moves between Music and Agents automatically, so the island can show the thing that matters now: current playback, active agent work, permission prompts, questions, or recently completed sessions.
- **Music controls**: Control Spotify or Apple Music from the notch, including playback, track details, artwork, progress, shuffle, repeat, love, volume, and quick open actions. Turn on **Lyrics** to follow the words in the Music tab or the closed notch (looked up on [LRCLIB](https://lrclib.net)), and **Live Equalizer** for bars that move with the sound.
- **Agent monitoring**: Track local coding-agent sessions from the menu bar or notch, including running state, waiting approvals, questions, completions, subagents, and usage summaries.
- **Shelf**: A place for what you're in the middle of. Jot notes and set reminders, or drop files, links and text on the notch and drag them out later. Turn on clipboard history to search, pin and paste what you've copied, and follow downloads as they arrive. Clipboard history stays on your Mac and skips what password managers mark as private. The Shelf replaces Myspace, and your notes, reminders and files move over by themselves.
- **Mirror**: A tab that turns the notch into a hand mirror: your camera, flipped like a mirror, with zoom and a camera picker. The camera is only on while the tab is open.
- **Vitals**: A live look at your Mac in the notch: CPU, memory, network traffic and battery with short history graphs, CPU temperature and fan speeds, free space on each disk, and your network details. Pick from four layouts (Detailed, Overview, List or Summary), and turn on alerts for each widget, in **Settings → Vitals**. It only samples while the tab is open, and your public IP is looked up only when you ask.
- **Fan control**: Run your Mac's fans your way from the Vitals tab: Automatic (macOS decides), Full speed, a timed Boost (5, 15 or 30 minutes), or your own presets, either a fixed speed or a curve that follows the CPU temperature. Edit presets and the curve in **Settings → Vitals → Fan control**. Whatever you pick, the fans go to full speed if the CPU reaches 95°C, and back to macOS whenever NotchTune quits. Automatic costs nothing; it needs a one-time helper install (see [Fan control](#fan-control)).
- **Audio**: Your AirPods and other Bluetooth devices in the notch. AirPods get a 3D model (it can follow your head, using the AirPods' own motion sensors), left, right and case batteries with charging, Control Center's noise control (Off, Transparency, Adaptive, Noise Cancellation, whichever your AirPods have) and their Spatial Audio state. Mice, keyboards, controllers and speakers show their battery. **Better mic audio**, ported from [Airband](https://tangled.org/kaeden.codes/airband), keeps AirPods Pro 2 or later and AirPods 4 in 48 kHz stereo while an app uses the mic, with an optional Instant Mic (macOS 26 or later, off by default). The tab only reads devices while it's open; Bluetooth, Motion and Microphone access are each asked for only when a feature needs them.
- **Tools**: An optional tab for everyday utilities: timers and a stopwatch, Keep Awake (for a while, or while an app or an agent is running, with the lid closed too), quick toggles, quitting apps, and Cleaning Mode for the keyboard. A running countdown or stopwatch shows in the closed notch.
- **Edit it in place**: Click the pencil beside the gear, or hold any tab or card, to rearrange the notch, take things away, or change a Vitals widget where it is. The + opens a library of everything you can add, with search.
- **Find anything**: Press ⌘K while the notch is open and type a few letters to start a timer, turn a feature on or off, or go to any tab or setting.
- **Window snapping and monitor control**: **Window Layout** snaps windows into halves, thirds, fourths or sixths at the screen's edges or with shortcuts. **Displays** answers your brightness and volume keys, on monitors that support DDC too, and shows the level on a soft, glowing dial that grows out of the notch, where you can click or drag it. Coming from Rectangle, one click copies your shortcuts and snap areas. Both are off until you turn them on.
- **DotStudio**: If you have [DotStudio](https://dotstudio.davidlam.online), the free screensaver and live wallpaper app, a tab for it: pause the wallpaper, change styles, and set lyrics and displays. Its menu bar icon goes away while the two are connected, and comes back when they aren't. Needs DotStudio 1.9.1 or later.
- **Dial or plush bar**: Brightness and volume grow out of the notch as a dial you can turn, or as a soft bar, with the icon and the number either side of the cutout. Pick it in **Settings → Appearance → Brightness and volume**. On a screen without a notch they grow out of its top edge.
- **Charging, your way**: The charger comes out as a dial, as one flat line whose word gives way to the time to full, or as two lines, with a soft green glow around the notch as strong as you like. Pick it in **Settings → Appearance → Charging**.
- **Usage & Limits**: Tokens, API value, models and projects for your coding agents, worked out from their logs on your Mac, with plan limits and when they reset. Force click (or right click) the numbers at the top of the open notch to see it all.
- **More optional features**: A command bar, screenshots (to a folder, the clipboard or both) and screen recording, per-app volume, window snapping, an app switcher with previews, Dock previews, smooth scrolling, mouse button shortcuts, text snippets, monitor brightness and more. Each one is a switch in Settings, on the page for what it does, and search at the top of the sidebar finds any of them. **Settings → Features** lists what you have on. A feature that's off runs nothing.
- **Haptics**: On a Force Touch trackpad, feel the notch's buttons, tab switches, a full ripple for play and pause, a lighter flick for skip and back, a rising "yes" for Allow and Send, a double knock for Deny and delete, a swoosh when you jump to a terminal, a soft nudge when an agent finishes, and a tick at every step of a dial or level, firmer the higher it goes. Each one can be retuned or turned off in **Settings → Appearance**.
- **Character personalization**: Choose from twenty pixel characters for the island, from the dino and Claude's Clawd to a goopy blob and Italian-brainrot favourites like Tung Tung Tung Sahur, set how much they move (Calm, Lively or Still), and style the MacBook notch and an external display separately or together with Sync.
- **Notification sounds**: 32 original bundled sounds, loudness-matched to the macOS alerts, alongside system and custom sounds.
- **Finished-task summaries**: When Claude Code or Codex finishes, the completion card shows what changed (files edited, tests run and their result, turn time), worked out locally from the session's own events.
- **Meeting heads-up**: Opt in to see your next calendar meeting in the notch a few minutes ahead, with a Join button for video links and an optional quiet mode during meetings. Calendars are read on your Mac only.
- **Notch-aware layouts**: Runs as a real notch surface on MacBook displays and falls back to a clean top-center bar on external or non-notch screens.
- **Local, native, and open source**: Built with SwiftUI and AppKit. No Electron shell, no telemetry, and no remote server dependency.
- **Automatic updates**: NotchTune updates itself quietly in the background, the way Figma does. It downloads only what changed since your version (a small Sparkle delta patch, with the full app as the fallback), prepares it, and shows an **Update** button in the notch and **Restart to Update** in Settings. One click swaps in the new version and relaunches, with no installer or disk image. Leave it, and it installs when NotchTune quits, or after a day once you've stepped away and no agent needs you. You can turn automatic downloads off in Settings.

## Supported Integrations

NotchTune currently supports Spotify and Apple Music for playback.

For coding agents, it supports Claude Code, Codex, Cursor, OpenCode, Gemini CLI, Antigravity, Kimi CLI, Qoder, Qwen Code, Factory, and CodeBuddy through local hooks, transcript discovery, and process matching where available.

Jump-back works with Terminal.app, Ghostty, cmux, Kaku, WezTerm, iTerm2, Warp, Rex, and tmux, as well as Codex.app and editors with integrated terminals: Cursor, VS Code, Windsurf, Trae, and the JetBrains IDEs.

## Quick Start

### Install The App

NotchTune needs an Apple Silicon Mac on macOS 14 or later.

Download the latest `NotchTune.dmg` from [Releases](https://github.com/dw2lam/NotchTune/releases), open it, and drag `NotchTune.app` into Applications. Run it from there: it can't update itself from the disk image or from Downloads.

This release isn't notarized yet, so macOS blocks the first launch. Right-click → **Open** no longer gets past that on macOS 15 and later. Try to open NotchTune, then go to **System Settings → Privacy & Security** and choose **Open Anyway**. If macOS says NotchTune is damaged, or you'd rather use Terminal, run:

```bash
xattr -dr com.apple.quarantine "/Applications/NotchTune.app"
```

The first launch opens a short setup assistant and a guided tour of the notch, covering your coding agents, permissions, and the look of the island. Both are in **Settings → General** if you want them again, and **Settings → Setup** manages agent hooks at any time. The assistant asks for the access NotchTune uses to find terminal windows and jump back to sessions. macOS 26 and earlier call it **Accessibility**, macOS 27 calls it **Device Control and Data Access**, and from 27.3 it is **System & App Protection Override**, granted per app; the steps shown match your Mac. **Settings → Permissions** lists everything NotchTune can ask for, what needs it, and whether it's allowed.

### Updates

You only install NotchTune once. After that it keeps itself up to date:

1. It checks for a new version every hour (or right away from **Settings → General → Check for Updates…**).
2. It downloads the update in the background. Usually that is a small patch with just what changed, often under 1 MB; if there's no patch for your version, it downloads the full app instead.
3. When the update is ready, an **Update** button appears in the notch and **Restart to Update** in Settings. Click either one and NotchTune swaps in the new version and relaunches in a second or two, with no disk image or installer.
4. If you don't click it, the update installs when NotchTune quits. If it's still waiting a day later, it installs by itself once you've been away from the Mac for a few minutes, as long as no agent is waiting for you and Mirror is closed.

To decide for yourself, turn off **Settings → General → Download updates automatically**. NotchTune still checks, tells you in Settings when a version is out, and leaves the rest to you.

Permissions you grant (camera for Mirror, calendars, Bluetooth, Motion and Microphone for Audio, Accessibility) are remembered between launches and across updates: releases are signed with one stable certificate, so macOS sees each update as the same app. Coming from 2.2.0 or earlier, macOS asks once more after that first update.

### Fan control

Only root can set fan speeds, so the first time you use fan control (**Settings → Vitals → Fan control → Install…**, or **Set up** in the Vitals tab) NotchTune asks for your administrator password once and installs a small helper:

- `/Library/PrivilegedHelperTools/app.notchtune.dev.FanHelper`, the helper itself, copied from inside NotchTune.app.
- `/Library/LaunchDaemons/app.notchtune.dev.FanHelper.plist`, which lets macOS start it when NotchTune asks.

The helper can only read fans, switch a fan between automatic and a set speed, and set a speed between that fan's own minimum and maximum. It answers only NotchTune, signed with the same certificate as the helper. It hands every fan back to macOS when NotchTune quits or crashes, stops answering for 15 seconds, or the helper starts or stops. macOS may show a "Background Items Added" notice when it's installed. When NotchTune updates the helper, it asks for your password once more.

To remove it, use **Settings → Vitals → Fan control → Uninstall…**. Or by hand:

```bash
sudo launchctl bootout system/app.notchtune.dev.FanHelper
sudo rm -f /Library/PrivilegedHelperTools/app.notchtune.dev.FanHelper /Library/LaunchDaemons/app.notchtune.dev.FanHelper.plist
sudo rm -rf "/Library/Application Support/app.notchtune.dev.FanHelper"
```

Fan control works on Apple silicon and Intel Macs with fans. On Macs without fans, the Vitals tab shows the temperature only.

### Run From Source

Clone the repo and run the app locally:

```bash
git clone https://github.com/dw2lam/NotchTune.git
cd NotchTune
zsh scripts/launch-dev-app.sh
```

To build the hook helper used by agent integrations:

```bash
swift build -c release
```

Or open the package in Xcode:

```bash
open Package.swift
```

## Development

This repository is a Swift package with native app, core bridge, hook helper, and setup targets. For more details on the project architecture, read the [documentation index](docs/index.md).

The helper scripts are the recommended way to exercise app-bundle behavior locally because they refresh the generated assets, helper binaries, and local dev bundle.

Useful commands:

```bash
swift build
swift test
zsh scripts/harness.sh
zsh scripts/launch-dev-app.sh
zsh scripts/package-app.sh
zsh scripts/make-release-deltas.sh <tag>   # delta patches + appcast for a release
```

## Credits

NotchTune builds on work from:

- [Tuneful](https://github.com/martinfekete10/Tuneful), originally developed by [Martin Fekete](https://github.com/martinfekete10), for native macOS playback controls and interface ideas.
- [Octane0411](https://github.com/Octane0411), for the dynamic notch integration and terminal-native AI tracking foundations that helped shape NotchTune.
- [Vorssaint](https://github.com/vorssaint/vorssaint-utils), for many of the optional features, ported or modelled on its source (GPL-3.0-or-later, see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)). NotchTune isn't affiliated with Vorssaint.
- [Airband](https://tangled.org/kaeden.codes/airband) by [Kaeden Murphy](https://tangled.org/kaeden.codes), for keeping AirPods in High Stereo while the mic is in use and Instant Mic, in the Gadgets tab (MIT, see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).

## What's Next

Opt-in screen context for AI assistance, more connectors, personalization options, and deeper agent workflows are planned as NotchTune continues to grow into a local-first control surface for music, personal notes, and coding agents.
