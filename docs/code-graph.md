# NotchTune Code Graph

A navigation map for humans and AI agents. Read this before touching unfamiliar
subsystems; update it when you add/move/remove a subsystem, coordinator, or
cross-target contract. Line counts drift — treat sizes as relative, not exact.

Swift 6.2 package, macOS 14+. Four products + two test targets
(`Package.swift`): `NotchTuneCore` (library, no external deps),
`NotchTuneApp` (app; deps Core + MarkdownUI + Sparkle), `NotchTuneHooks`
(hook CLI), `NotchTuneSetup` (installer CLI).

## The one-paragraph mental model

Agent hooks shell out to the `NotchTuneHooks` CLI, which forwards the payload
over a Unix socket to the in-app `BridgeServer`. The server decodes per-agent
payloads into `AgentEvent`s; `AppModel.applyTrackedEvent` funnels every event
(bridge, Codex app-server, launch discovery) through `SessionState.apply(_:)`
— the **single source of truth** for session mutations — then pushes a state
snapshot back to the server (so hook responses can consult it) and the island
UI re-renders. Approvals/answers flow the reverse path as `BridgeCommand`s.
Hooks **fail open**: if the app is down, the agent runs unchanged.

```
agent → NotchTuneHooks CLI → unix socket (NDJSON/BridgeCodec) → BridgeServer
      → AgentEvent → AppModel.applyTrackedEvent → SessionState.apply
      → @Observable AppModel → IslandPanelView / notch surfaces
```

## AppModel ownership graph

`Sources/NotchTuneApp/AppModel.swift` (@Observable, central owner):

```
AppModel
├── state: SessionState                  // didSet → bridgeServer.updateStateSnapshot
├── hooks: HookInstallationCoordinator   // per-agent installs, usage monitors, intentStore
├── overlay: OverlayUICoordinator        // open/close/pop, fullscreen, pointer exit
│     └── OverlayPanelController         // NSPanel + NotchHostingView + NotchEventMonitors
├── tour: OnboardingTourController       // guided notch tour state machine
├── discovery: SessionDiscoveryCoordinator     // launch-time registry restore + transcript scan
├── monitoring: ProcessMonitoringCoordinator   // adaptive 2s/5s liveness loop (idle-guarded)
├── codexAppServer: CodexAppServerCoordinator  // Codex.app thread events
├── playerManager: MusicPlayerManager    // Spotify/Apple Music via ScriptingBridge
├── updateChecker: UpdateChecker         // Sparkle; wired in AppModel+Updates
└── bridgeServer/bridgeClient (private)  // socket server + observer stream
```

Back-references are `weak` (e.g. `OverlayUICoordinator.appModel`). Coordinators
get `stateAccessor` closures instead of holding state.

## Subsystem → file map

### NotchTuneCore
| Subsystem | Files |
|---|---|
| Session model + reducer | `SessionState.swift` (reducer; ONLY place sessions mutate), `AgentEvent.swift` (versioned schema), `AgentSession.swift` (+`SessionOrigin`: `.demo` is excluded from all persistence), `AgentHookIntent.swift` (`AgentIdentifier`), `AgentIntentStore.swift` (intents + onboarding progress, UserDefaults) |
| Bridge/IPC | `BridgeServer.swift` (per-agent `handleXHook`), `BridgeTransport.swift` (socket paths, codec), `BridgeCommandClient.swift` (sync, used by CLI), `LocalBridgeClient.swift` (async observer stream) |
| Finished-task summary | `TaskSummary.swift` (`TaskTurnActivity`: one turn's files/commands/tests; `TaskActivityTracker`: per-session turns from Claude-format hooks + Codex's opt-in PostToolUse, owned by BridgeServer, reset on UserPromptSubmit, read at Stop into `SessionCompleted.taskSummary` → `AgentSession.taskSummary`; Codex's standard install is summarised from its rollout in `CodexRolloutReducer` (`exec_command_end` / `patch_apply_end`), delivered by the rollout watcher's completion; `TaskActivityClassifier` + `ShellCommandLine`: tool names per agent, segment-anchored test runners and whether the exit status is the runner's (pipes/`;`/`||` → just "ran"), exit codes). Persisted in the Claude/Codex registry records. UI: `Views/TaskSummaryLine.swift` (`TaskSummaryParts`) on `CompletionToastView`, done list rows, and the finished peek in `IslandLiveActivity` |
| Per-agent integrations (pattern: `XHooks` payload + `XHookInstaller` + `XHookInstallationManager`) | Claude (`ClaudeHooks/…/ClaudeUsage/ClaudeSessionRegistry/ClaudeTranscriptDiscovery/ClaudeStatusLineInstallationManager`), Codex (`CodexHooks/CodexSessionTracking/CodexAppServer/CodexUsage`), Gemini, Cursor (+registry/transcript), Antigravity, Kimi (reuses Claude shape), OpenCode (plugin-based), Warp (`WarpProcessResolver/WarpSQLiteReader`). CC-forks Qoder/Qwen/Factory/CodeBuddy reuse the Claude installer with a different home dir |
| Integration doctor | `IntegrationDoctor.swift` (status per agent), `HookAgentCatalog.swift` (every agent's paths + detection), `HookRoundTripTest.swift` (Test hook), `HookRepairPolicy.swift` (repair only `.installed`), `ClaudeHookPolicy.swift`, `CodexHookTrustProbe.swift`, `HookDropLog.swift`, `HookActivityStore.swift`. UI: `Views/IntegrationDoctorCard.swift` |
| Install/health shared | `HookConfigFile.swift` (missing vs unreadable; every installer reads through it), `BoundedProcess.swift` (deadlines), `OpenHookValue.swift` (`.unknown(String)` enums, lenient decoding), `HookTerminalContext.swift` (which terminal and pane an agent runs in), `HookTerminalProbe.swift`, `CodexTOMLDocument.swift`, `HookHealthCheck.swift`, `HooksBinaryLocator.swift`, `HookSkipConfiguration.swift`, `LegacyInstallMigration.swift` (OpenIsland→NotchTune data migration; runs first in `NotchTuneMain.main`) |

### NotchTuneApp
| Subsystem | Files |
|---|---|
| Shell | `NotchTuneApp.swift` (entry `NotchTuneMain` → migration → SwiftUI App), `AppModel.swift`, `AppModelTypes.swift` (NotchStatus/IslandTab/preferences enums) |
| Overlay windowing | `OverlayPanelController.swift` (panel widths live here), `OverlayUICoordinator.swift`, `OverlayDisplayConfiguration.swift`, `FullscreenDisplayDetection.swift`, `CGSSpacePrivate.swift`, `IslandChromeMetrics.swift`, `IslandSurface.swift` |
| Island UI | `Views/IslandPanelView.swift` (panel composition, header lanes, glass wiring, tour coach mount), `Views/IslandSessionRow.swift` (a session's row and notification card, row height estimate), `Views/StructuredQuestionPromptView.swift` (an agent's question), `Views/V6NotchContent.swift` (closed pill + music surfaces + `IslandPreviewPill`), `Views/UnifiedBars.swift` (glyph; idle 8fps), `Views/LiquidGlass.swift` (settings + `IslandSurfaceBackground`), shapes (`NotchShape.swift` = `GrowingNotchShape`+clip modifier, `OpenedIslandSurfaceShape.swift`, `V6ClosedPillShape.swift` w/ `V6Palette`), `IslandDesignPalette.swift` (status tints) |
| Music | `Music/MusicPlayerManager.swift` (facade; 1s timer only while panel visible; paused-skip for Apple Events), backends `MusicSpotifyManager/MusicAppleMusicManager/MusicNoneManager` (: `MusicPlayerProtocol`), SB glue `MusicApplication/SpotifyApplication`, `Views/Music/*` panel views |
| Shelf (replaced Myspace) | `Tools/Shelf/Notes/` (notes + reminders; `NotesFile` imports `Myspace/thoughts.json` once, `MyspaceFolder` hands its files to the file shelf), `Tools/Shelf/Files/` (parked files; drops on the closed notch via `OverlayPanelController.acceptDrop`), `Clipboard/`, `Downloads/`, `Snippets/`, `RecoverableJSONFile.swift` (`.bak` + `.corrupt-<date>`, per-element decode; also the music library) |
| Failures | `AppNotice.swift` (`AppModel.post`; `AppNoticeDelivery` decides banner / toast / wait), `Views/NoticeBanner.swift`. `lastActionMessage` is only a log line: anything that fails after the user asked for it posts a notice |
| Onboarding | `OnboardingTourController.swift` (phase machine; demo session id `onboarding-tour-demo`), `Views/Onboarding/` (wizard `OnboardingView`+`OnboardingSteps`, `OnboardingTheme`, `TourCoachView`) |
| Hooks (app side) | `HookInstallationCoordinator.swift` (install/uninstall + busy flags + usage monitors: Claude 20s / Gemini 60s / Codex 120s, diff-guarded writes) |
| Session tracking / jump-back | `ProcessMonitoringCoordinator.swift` (adaptive 2s/5s loop, woken by bridge events + agent-exit kqueue watchers; AppleScript probes SKIPPED when no live sessions + no agent processes), `ActiveAgentProcessDiscovery.swift` + `NativeProcessInspector.swift` (sysctl/libproc; ps/lsof only as fallback), `TerminalSnapshotRound.swift` (one terminal query shared by probe + resolver), `ForegroundTerminalSessionProbe.swift`, `TerminalSessionAttachmentProbe.swift`, `TerminalJumpService.swift`, `TerminalJumpTargetResolver.swift`, `TerminalTextSender.swift`, `KeystrokeInjector.swift` (AX), `TimedProcess.swift` (subprocess with a deadline, for jumps and the probe) |
| Settings | `Views/SettingsView.swift` (tabs incl. Setup + Onboarding entries), `Views/AppearanceSettingsPane.swift`, `NudgeSettings.swift`, `NotificationSoundService.swift`, `LaunchAtLoginService.swift`, `UpdateChecker.swift` + `AppModel+Updates.swift`, `Localization/LanguageManager.swift`, `ResourceBundle.swift` |
| Search in the notch (⌘K) | `Editor/NotchSearch.swift` (what it finds, ranks and runs; `handleNotchSearchKey`, called by `OverlayPanelController`), `Editor/NotchSearchView.swift`; features add what they can run in `ToolModule.searchActions` |
| Vitals tab | `Views/SystemPanelView.swift` (tiles), `Views/SystemThermalCard.swift` (Fans), `Views/VitalsWidgetGrid.swift` (click / press-and-hold arrange), `System/SystemMetricsSampler.swift` + `SystemMetricsReader.swift` (reads only `VitalsLayout.demand`), `System/SystemMetricsMath.swift` (`SystemMetricsFormat`, incl. each widget's Value/Percentage figure). Saved layout = `System/VitalsLayout.swift` (order, hidden, options, `figureStyles`: per-widget `VitalsFigureStyle`, only non-default choices stored; GPU/Network have none) via `VitalsLayoutStore` (UserDefaults `vitals.layout`). Settings: `Views/VitalsLookSettingsCard.swift` + `Views/VitalsWidgetsSettingsCard.swift` (each widget's figures, volumes, lines and alerts) on the Vitals page (`NotchTabSettingsPages`). Figures switch in the notch via each tile's context menu (a click already flips CPU/Memory/Battery and reveals a volume). No closed-notch surface shows a Vitals figure |
| Harness/debug | `HarnessLaunchConfiguration/HarnessRuntimeMonitor/HarnessArtifactRecorder.swift`, `IslandDebugScenario.swift` (`loadDebugSnapshot` REPLACES SessionState — never use it for additive injection; use `SessionState.insertSession`) |

## Notch states and the close sequence

- `ClosedNotchState` is the one place that decides what the closed notch shows (`musicNotification`, `compactMusic`, `hidden`, `liveActivity`, `pill`, in that order of precedence). Size, position and the close target read it; add a new closed state there first.
- A close runs as one motion, and nothing under it may move: the shape morphs straight to the resting state (`closesIntoHardwareNotch` only for `hidden`), and `OverlayUICoordinator.updateCloseMorph` owns the phase: `presentedSurface` / `presentedOpenReason` keep the panel's content, Mirror's tab reset waits, and the window holds its frame (`isHoldingFrameForClose`), all ending together at `CloseMorph.settled`. The timeline's order lives in `CloseMorph`.
- A notice never opens under a close, an agent's card, a file drag, boot or a full-screen app: it waits (`AppNoticeDelivery`) and `OverlayUICoordinator.deliverNotice` retries when any of those ends. With the notch closed it opens passively as `IslandSurface.notice` (no sound, no key focus, no tab change); `presentedNotice` keeps it on the panel through the close.
- The closed surface must be solid before the opened surface unmounts, or the notch blinks empty. `NOTCHTUNE_HARNESS_FILMSTRIP=1` or `close` records a close frame by frame to check it.

## Approvals and questions

- A request lives on the session (`permissionRequest` / `questionPrompt`), and only there: it isn't persisted, so `withoutOrphanedAttention` demotes a restored attention phase, and `hasPendingRequest` is what "blocked on the user" means (an attention phase alone can be a ghost).
- `BridgeServer.pendingClaudeInteractions` queues hooks per session: a session shows one request, the next is presented when it's settled. Tool-call hooks settle only their own request; turn boundaries clear all of them.
- `AppModel+AttentionQueue` orders blocked sessions by wait for the one card on screen: nothing displaces a card an agent is blocked on, and every way a card goes (`OverlayUICoordinator.closeNotificationCardOrAdvance`, `notchClose`) hands over to the next. Keep new close paths on those two.
- An answer carries the id of the request it was given for, from the card through `BridgeCommand` to the hook. It's applied optimistically; a failed send restores the request (`restoreUndeliveredRequest`).
- `AlwaysAllowOffer` decides whether and what "Always Allow" grants. `PermissionRequest.commandPreview` is the card's command; past `characterLimit` it's marked truncated and bare Return won't approve it.

## Size outliers (organization candidates)

IslandPanelView (~3.3k), BridgeServer (~2.9k), AppModel (~2.4k),
AppearanceSettingsPane (~1.7k), CodexSessionTracking, SettingsView,
HookInstallationCoordinator, OverlayPanelController, ClaudeHooks,
TerminalSessionAttachmentProbe, TerminalJumpService (each ~1.3–1.5k).
These are god-files; prefer extracting cohesive subviews/handlers when touching
them rather than growing them further.

## Updates

`UpdateChecker` wraps Sparkle. Returning true from `willInstallUpdateOnQuit`
keeps the update behind our own button but holds Sparkle's session open, so no
further check runs until it installs; `UpdateAutoInstall` is what guarantees that
happens (a day old, user idle, no agent waiting, Mirror closed). Its timer exists
only while an update is prepared. Scheduled updates Sparkle can't take silently
stay out of sight through the gentle-reminder delegate and show in Settings.

## Idle-performance contracts (don't regress these)

- Process monitor: agent discovery is in-process (sysctl/libproc — never spawn
  `ps`/`lsof` per tick; they are only the fallback). Ticks run every 2s while
  anything changes / a session needs attention, otherwise every 5s; bridge
  events and agent exits (kqueue) wake it early, never <2s apart.
- Terminal AppleScript/tmux/CLI queries: once per round, shared by
  `TerminalSessionAttachmentProbe` and `TerminalJumpTargetResolver`; a round
  is reused until processes/sessions/running terminals change, it failed, or
  it is 10s old; never for terminals that aren't running; nothing at all with
  no tracked live sessions and no agent processes. A terminal that keeps
  failing (denied Automation) is held back on its own by
  `TerminalQueryBackoff`: 15s doubling to 60s after three failures.
  `NOTCHTUNE_MONITOR_BENCH=1 swift test --filter ProcessMonitorBenchmarkTests`
  measures per-tick and per-minute cost.
- Closed-pill glyph: idle 8fps / waiting 15fps / running display-rate;
  `glyphPaused` freezes it when opened/fullscreen/auto-hidden.
- Usage monitors: Claude 20s, Gemini 60s, Codex 120s; `@Observable` writes are
  diff-guarded (no-op refresh must not invalidate views).
- Music: 1s timer only while the music panel is visible; while paused only
  `pollForTrackChanges` talks to the player (no volume/seek/settings events).
  The Automation check runs every 5s, off the main thread, only while the tab
  is on screen.
- Glass: backdrop renders OUTSIDE the morph clip; after an opened-window
  resize settles, `glassResolveTick` re-renders it (blur-fallback fix).
- Registry persistence: debounced 250ms, off-main, filters `.demo` origin.

## Conventions (enforced by review)

- `SessionState.apply(_:)` is the single source of truth for session mutations.
- All Core models `Sendable + Codable`; Core has no UI imports.
- Hooks fail open; only a denied PreToolUse writes a blocking directive.
- Installers read configs through `HookConfigFile` and never delete one; automatic repair goes through `HookRepairPolicy`.
- A hook install or uninstall failure posts an `AppNotice` via `HookInstallationCoordinator.onFailure`.
- Adding an agent = Core payload/installer/manager + `BridgeServer.handleXHook`
  + CLI `--source x` branch + AppModel passthroughs + Setup pane row.
- Never `git --amend`/`reset --hard`; conventional commits.
- Rename legacy: on-disk state contracts keep `open-island` names on purpose
  (sidecar manifests, managed-hook markers, /tmp cache/sockets) so existing
  installs stay recognized. See `LegacyInstallMigration`.

## Operational scripts (uncalled by CI but intentional)

- `scripts/clean-user-env.sh` — wipe a user environment of NotchTune (+legacy
  OpenIsland/VibeIsland generations) for fresh-install testing.
- `scripts/export-signing-backup.sh` — back up the release certificate and
  Sparkle key; see `docs/release-signing.md`.
- `scripts/replay-bridge-scenarios.py` — manual UI verification via replayed
  bridge traffic.
- `scripts/verify-ghostty-jumps.sh` — drives the env-gated
  `TerminalJumpServiceTests` Ghostty integration test.

## Deeper docs

`docs/architecture.md`, `docs/product.md`, `docs/hooks.md`,
`docs/notch-surface-model.md`, `docs/session-state-refactor.md`,
`docs/releasing.md` (+`release-signing.md`, `packaging.md`),
`docs/worktree-workflow.md`, `AGENTS.md`, `CLAUDE.md`.
