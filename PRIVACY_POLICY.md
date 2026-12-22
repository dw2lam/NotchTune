# Privacy Policy

**Last updated: 2026-12-21**

NotchTune is a macOS app that runs on your Mac. It has no account, no server of
its own, and no analytics, telemetry, crash reporting or tracking SDKs. Nothing
about you or your work is sent to its developer.

## What's stored on your Mac

These stay on your Mac until you delete them. Most live in
`~/Library/Application Support/NotchTune`:

- **Music** (`Music/library.json`): the last Apple Music library it read, the
  Spotify links you pinned, and a history of the Spotify tracks it saw playing.
- **Session records**: recent agent sessions, including titles, summaries,
  working directories and the prompts you gave them, so sessions survive a
  restart. Records older than 24 hours are dropped the next time the file is
  saved.
- **Shelf** (`Shelf`): your notes and reminders, the files, text and links you
  park, and the clipboard history if you turn it on. A parked file stays where it
  is and the Shelf remembers the place, except for pictures and attachments that
  aren't files yet, and files from Myspace, which it keeps. All of it is readable
  only by you. Clipboard history is left out of backups.
  Anything a password manager marks as private is never kept, and you can limit
  how much is kept, or clear it, in Settings.
- **Usage figures** (`AgentUsage`): token counts worked out from your agents'
  logs, so they needn't be read twice.
- **Lyrics** you looked up, in `~/Library/Caches`.
- **Settings**, in the app's macOS preferences.
- **The hooks helper** and a local socket, which is how your agents reach the
  app. Usage figures are cached in `/tmp`.

The Audio tab reads your Bluetooth devices' names, batteries and AirPods
settings from macOS while it's open, plus the AirPods battery cache macOS keeps
in `~/Library/Preferences/com.apple.AudioAccessory.plist` (read-only, to tell
whether they're charging). None of it is saved or sent anywhere.

NotchTune also reads agent transcripts and configuration on your Mac (for example
`~/.claude` and `~/.codex`) to find sessions, and adds hooks to those agents'
configuration files. You can remove the hooks in Settings → Setup.

## What goes over the network

NotchTune doesn't listen on the network; agents talk to it over a local socket.
It makes these outgoing connections:

- **GitHub**, to check for updates about once an hour and to download them. GitHub
  sees your IP address and NotchTune version, as with any download.
- **Spotify**, when you paste a Spotify link: the link is sent to Spotify's
  `open.spotify.com/oembed` service to look up its title and artwork.
- **Artwork hosts**: album art for what's playing and for your Music tab is
  downloaded from the addresses Spotify and the Music app supply.
- **Images in agent messages**: if a finished agent's message contains an image
  link, the image is fetched from wherever it's hosted.
- **ipify**, only when you click Show next to Public IP on the Vitals tab: one
  request to `api.ipify.org`, which sees your IP address and answers with it. The
  address is kept in memory only and forgotten when your network changes.
- **Apple's speed test**, only when you click Run test on the Vitals tab: macOS's
  own `networkQuality` tool measures your connection against Apple's servers. The
  rest of the Vitals tab reads your Mac locally and sends nothing.

These come from optional features that are off until you turn them on:

- **LRCLIB**, for Lyrics: the playing track's title, artist, album and length go to
  `lrclib.net`, once per track, when its lyrics would show.
- **Update feeds**, for App Updates: each app's own update address, and Apple for
  App Store apps, are asked for the latest version when you check.
- **Homebrew**, for the Homebrew tool: it runs your own `brew` command, which goes
  online as it does in a terminal.
- **Your search engine**, for the Command Bar: a web search opens in your browser
  when you pick it, and nothing is sent while you type.

Links you click, like a meeting's Join button, open in your own apps.

## Permissions

Each of these is yours to grant or refuse in System Settings:

- **Camera**: used only while the Mirror tab is open. Nothing is recorded, stored
  or sent anywhere.
- **Calendars**: off until you turn on meeting heads-ups, then read on your Mac
  only.
- **Automation**: to jump back to your terminals and editors, to send them
  keystrokes through System Events, to read and control Spotify and Music, and to
  run Quick Toggles you click, like dark mode or emptying the Trash.
- **Accessibility** (macOS 27 calls it Device Control and Data Access, and 27.3
  System & App Protection Override): to find terminal windows and jump back to a
  session, and for optional features that arrange windows, paste, or change how
  your mouse and keyboard behave. Keys and clicks are handled as they happen and
  never recorded.
- **Input Monitoring**: only for optional features that listen for a mouse button
  or a key, under the same rule.
- **Screen Recording**: only for screenshots, recordings, copying text from the
  screen, and window previews. Pictures stay on your Mac.
- **Audio recording**: only for per-app volume, the live equalizer, and sound in
  recordings you start. Outside those recordings, no sound is kept.
- **Full Disk Access**: optional, for the Cleaner and Uninstaller to see more
  files.
- **Notifications**: for your reminders, timers and alerts you turn on.
- **Bluetooth**: to list your Bluetooth devices and their batteries, and to
  switch your AirPods' noise control when you pick a mode, while the Audio tab
  is open. macOS asks the first time you open it.
- **Motion & Fitness**: only if you turn on Follow my head in Audio, to turn
  the 3D AirPods with your head while the tab is open. Head movement is used live
  and never recorded.
- **Microphone**: only if you turn on Instant Mic in Audio, or your voice in a
  screen recording. Instant Mic keeps your AirPods mic ready with an empty audio
  stream; no sound is captured, recorded, stored or sent anywhere. Better mic audio itself switches your AirPods'
  Bluetooth audio mode and needs no permission.

## Contact

Questions about this policy are welcome at
https://github.com/dw2lam/NotchTune/issues.
