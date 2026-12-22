import Foundation
import Testing
@testable import NotchTuneCore

struct CodexSessionTrackingTests {
    @Test
    func codexSessionStoreRoundTripsTrackedSessions() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-tracking-\(UUID().uuidString)", isDirectory: true)
        let fileURL = rootURL.appendingPathComponent("session-terminals.json")
        let store = CodexSessionStore(fileURL: fileURL)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let records = [
            CodexTrackedSessionRecord(
                sessionID: "codex-session-1",
                title: "Codex · open-island",
                origin: .live,
                attachmentState: .attached,
                summary: "Inspecting rollout watcher.",
                phase: .running,
                updatedAt: Date(timeIntervalSince1970: 1_000),
                jumpTarget: JumpTarget(
                    terminalApp: "Ghostty",
                    workspaceName: "open-island",
                    paneTitle: "codex ~/Personal/open-island"
                ),
                codexMetadata: CodexSessionMetadata(
                    transcriptPath: "/tmp/rollout.jsonl",
                    initialUserPrompt: "Start by checking the rollout watcher.",
                    lastUserPrompt: "Check the rollout watcher state.",
                    lastAssistantMessage: "Inspecting rollout watcher.",
                    currentTool: "exec_command",
                    currentCommandPreview: "git status -sb"
                )
            )
        ]

        try store.save(records)
        let reloaded = try store.load()

        #expect(reloaded == records)
        #expect(reloaded.first?.session.codexMetadata?.transcriptPath == "/tmp/rollout.jsonl")
        #expect(reloaded.first?.session.codexMetadata?.initialUserPrompt == "Start by checking the rollout watcher.")
        #expect(reloaded.first?.session.codexMetadata?.lastUserPrompt == "Check the rollout watcher state.")
        #expect(reloaded.first?.session.origin == .live)
        #expect(reloaded.first?.session.attachmentState == .attached)
    }

    @Test
    func codexTrackedSessionRecordRejectsDemoAndLegacyMockSessions() {
        let liveRecord = CodexTrackedSessionRecord(
            sessionID: "codex-live-1",
            title: "Codex · live",
            origin: .live,
            attachmentState: .attached,
            summary: "Working",
            phase: .running,
            updatedAt: .now
        )
        let demoRecord = CodexTrackedSessionRecord(
            sessionID: "codex-demo-1",
            title: "Codex · demo",
            origin: .demo,
            attachmentState: .attached,
            summary: "Working",
            phase: .running,
            updatedAt: .now
        )
        let legacyMockRecord = CodexTrackedSessionRecord(
            sessionID: "codex-backend-server",
            title: "backend server",
            summary: "REST endpoints built. Tests are green.",
            phase: .completed,
            updatedAt: .now
        )
        let debugScenarioRecord = CodexTrackedSessionRecord(
            sessionID: "session-approval",
            title: "Codex · open-island",
            origin: .live,
            attachmentState: .attached,
            summary: "Approval needed",
            phase: .waitingForApproval,
            updatedAt: .now
        )

        #expect(liveRecord.shouldRestoreToLiveState)
        #expect(!demoRecord.shouldRestoreToLiveState)
        #expect(!legacyMockRecord.shouldRestoreToLiveState)
        #expect(!debugScenarioRecord.shouldRestoreToLiveState)
    }

    @Test
    func codexRestorableSessionAlwaysStartsStale() {
        let record = CodexTrackedSessionRecord(
            sessionID: "codex-live-1",
            title: "Codex · open-island",
            origin: .live,
            attachmentState: .attached,
            summary: "Working",
            phase: .running,
            updatedAt: .now
        )

        #expect(record.session.attachmentState == .attached)
        #expect(record.restorableSession.attachmentState == .stale)
    }

    @Test
    func codexSessionStoreLoadsLegacyRecordsWithoutAttachmentState() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-legacy-tracking-\(UUID().uuidString)", isDirectory: true)
        let fileURL = rootURL.appendingPathComponent("session-terminals.json")
        let store = CodexSessionStore(fileURL: fileURL)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let legacyJSON = """
        [
          {
            "codexMetadata" : {
              "currentTool" : "exec_command",
              "lastAssistantMessage" : "Inspecting rollout watcher.",
              "transcriptPath" : "/tmp/rollout.jsonl"
            },
            "origin" : "live",
            "phase" : "running",
            "sessionID" : "codex-session-legacy",
            "summary" : "Inspecting rollout watcher.",
            "title" : "Codex · open-island",
            "updatedAt" : "1970-01-01T00:16:40Z"
          }
        ]
        """
        try legacyJSON.write(to: fileURL, atomically: true, encoding: .utf8)

        let records = try store.load()

        #expect(records.count == 1)
        #expect(records.first?.attachmentState == .stale)
        #expect(records.first?.session.attachmentState == .stale)
    }

    @Test
    func codexRolloutReducerTracksPromptCommandAndCompletion() {
        let initialLines = [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Check the rollout watcher status.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.894Z",
                type: "response_item",
                payload: [
                    "type": "function_call",
                    "name": "exec_command",
                    "arguments": "{\"cmd\":\"git status -sb\"}",
                ]
            ),
        ]
        let initialSnapshot = CodexRolloutReducer.snapshot(for: initialLines)
        let initialEvents = CodexRolloutReducer.events(
            from: nil,
            to: initialSnapshot,
            sessionID: "codex-session-1",
            transcriptPath: "/tmp/rollout.jsonl"
        )

        #expect(initialSnapshot.initialUserPrompt == "Check the rollout watcher status.")
        #expect(initialSnapshot.lastUserPrompt == "Check the rollout watcher status.")
        #expect(initialSnapshot.currentTool == "exec_command")
        #expect(initialSnapshot.currentCommandPreview == "git status -sb")
        #expect(initialEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.initialUserPrompt == "Check the rollout watcher status." }))
        #expect(initialEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.lastUserPrompt == "Check the rollout watcher status." }))
        #expect(initialEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentCommandPreview == "git status -sb" }))
        #expect(initialEvents.contains(where: { $0.trackedActivityUpdate?.summary == "Running command." }))

        let finalSnapshot = CodexRolloutReducer.snapshot(
            for: initialLines + [
                rolloutLine(
                    timestamp: "2026-04-02T04:03:45.000Z",
                    type: "event_msg",
                    payload: [
                        "type": "agent_message",
                        "message": "Inspecting README and current hooks config.",
                    ]
                ),
                rolloutLine(
                    timestamp: "2026-04-02T04:03:46.000Z",
                    type: "event_msg",
                    payload: [
                        "type": "task_complete",
                        "last_agent_message": "Rollout watcher is wired and verified.",
                    ]
                ),
            ]
        )
        let finalEvents = CodexRolloutReducer.events(
            from: initialSnapshot,
            to: finalSnapshot,
            sessionID: "codex-session-1",
            transcriptPath: "/tmp/rollout.jsonl"
        )

        #expect(finalSnapshot.phase == .completed)
        #expect(finalSnapshot.currentTool == nil)
        #expect(finalSnapshot.currentCommandPreview == nil)
        #expect(finalEvents.contains(where: { $0.trackedSessionCompletion?.summary == "Rollout watcher is wired and verified." }))
        #expect(finalEvents.contains(where: { $0.trackedSessionCompletion?.isInterrupt != true }))
        #expect(finalEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentTool == nil }))
        #expect(finalEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentCommandPreview == nil }))
    }

    @Test
    func codexRolloutReducerAlignsCodexResponseItemStatuses() {
        var snapshot = CodexRolloutSnapshot()

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Check the Codex statuses.",
                ]
            ),
            to: &snapshot
        )
        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "response_item",
                payload: [
                    "type": "reasoning",
                    "summary": [],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == nil)
        #expect(snapshot.currentCommandPreview == nil)
        #expect(snapshot.summary == "Thinking.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "response_item",
                payload: [
                    "type": "web_search_call",
                    "status": "completed",
                    "action": [
                        "type": "search",
                        "query": "Codex rollout ResponseItem",
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "web_search")
        #expect(snapshot.currentCommandPreview == "Codex rollout ResponseItem")
        #expect(snapshot.summary == "Running web search.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:47.000Z",
                type: "response_item",
                payload: [
                    "type": "function_call_output",
                    "call_id": "call-1",
                    "output": "done",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == nil)
        #expect(snapshot.currentCommandPreview == nil)
        #expect(snapshot.summary == "Thinking.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:48.000Z",
                type: "response_item",
                payload: [
                    "type": "image_generation_call",
                    "id": "ig-1",
                    "status": "completed",
                    "revised_prompt": "A status diagram",
                    "result": "base64",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "image_generation")
        #expect(snapshot.currentCommandPreview == "A status diagram")
        #expect(snapshot.summary == "Running image generation.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:49.000Z",
                type: "response_item",
                payload: [
                    "type": "local_shell_call",
                    "status": "in_progress",
                    "action": [
                        "type": "exec",
                        "command": ["zsh", "-lc", "swift test --filter CodexSessionTrackingTests"],
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "exec_command")
        #expect(snapshot.currentCommandPreview == "swift test --filter CodexSessionTrackingTests")
        #expect(snapshot.summary == "Running command.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:50.000Z",
                type: "response_item",
                payload: [
                    "type": "tool_search_call",
                    "execution": "search docs",
                    "arguments": [
                        "query": "Codex EventMsg",
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "tool_search")
        #expect(snapshot.currentCommandPreview == "search docs")
        #expect(snapshot.summary == "Running tool search.")
    }

    @Test
    func codexRolloutReducerAlignsCodexEventMessageStatuses() {
        var snapshot = CodexRolloutSnapshot()

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "exec_command_begin",
                    "command": ["zsh", "-lc", "git status -sb"],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "exec_command")
        #expect(snapshot.currentCommandPreview == "git status -sb")
        #expect(snapshot.summary == "Running command.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "exec_command_end",
                    "command": ["zsh", "-lc", "git status -sb"],
                    "stdout": "",
                    "stderr": "",
                    "exit_code": 0,
                    "status": "completed",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == nil)
        #expect(snapshot.currentCommandPreview == nil)
        #expect(snapshot.summary == "Thinking.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "event_msg",
                payload: [
                    "type": "terminal_interaction",
                    "stdin": "y\n",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "write_stdin")
        #expect(snapshot.currentCommandPreview == "y")
        #expect(snapshot.summary == "Running input.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:47.000Z",
                type: "event_msg",
                payload: [
                    "type": "patch_apply_begin",
                    "changes": [
                        "Sources/NotchTuneCore/CodexSessionTracking.swift": [:],
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "apply_patch")
        #expect(snapshot.currentCommandPreview == "CodexSessionTracking.swift")
        #expect(snapshot.summary == "Running patch.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:48.000Z",
                type: "event_msg",
                payload: [
                    "type": "patch_apply_end",
                    "success": true,
                    "changes": [
                        "Sources/NotchTuneCore/CodexSessionTracking.swift": [:],
                    ],
                    "status": "completed",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == nil)
        #expect(snapshot.summary == "Thinking.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:49.000Z",
                type: "event_msg",
                payload: [
                    "type": "web_search_end",
                    "query": "Codex statuses",
                    "action": [
                        "type": "find_in_page",
                        "pattern": "ResponseItem",
                        "url": "https://github.com/openai/codex",
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "web_search")
        #expect(snapshot.currentCommandPreview == "'ResponseItem' in https://github.com/openai/codex")
        #expect(snapshot.summary == "Running web search.")
    }

    @Test
    func codexRolloutReducerKeepsCompletionAfterTrailingToolEvents() {
        let snapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Finish this turn.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "task_complete",
                    "last_agent_message": "Final answer stays visible.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "event_msg",
                payload: [
                    "type": "exec_command_end",
                    "command": ["zsh", "-lc", "git status -sb"],
                    "stdout": "",
                    "stderr": "",
                    "exit_code": 0,
                    "status": "completed",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:47.000Z",
                type: "response_item",
                payload: [
                    "type": "function_call_output",
                    "call_id": "call-1",
                    "output": "done",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:48.000Z",
                type: "event_msg",
                payload: [
                    "type": "patch_apply_end",
                    "success": true,
                    "changes": [:],
                    "status": "completed",
                ]
            ),
        ])

        #expect(snapshot.phase == .completed)
        #expect(snapshot.isCompleted)
        #expect(!snapshot.isInterrupted)
        #expect(snapshot.currentTool == nil)
        #expect(snapshot.currentCommandPreview == nil)
        #expect(snapshot.summary == "Final answer stays visible.")
        #expect(snapshot.updatedAt == Date(timeIntervalSince1970: 1_775_102_628))
    }

    @Test
    func codexRolloutReducerMarksTurnAbortedAsInterruptedCompletion() {
        let initialSnapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the completion notification behavior.",
                ]
            ),
        ])
        let interruptedSnapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the completion notification behavior.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "turn_aborted",
                    "reason": "interrupted",
                ]
            ),
        ])
        let events = CodexRolloutReducer.events(
            from: initialSnapshot,
            to: interruptedSnapshot,
            sessionID: "codex-session-1",
            transcriptPath: "/tmp/rollout.jsonl"
        )

        #expect(interruptedSnapshot.phase == .completed)
        #expect(interruptedSnapshot.isInterrupted)
        #expect(events.contains(where: {
            $0.trackedSessionCompletion?.summary == "Codex turn was interrupted."
                && $0.trackedSessionCompletion?.isInterrupt == true
        }))
    }

    @Test
    func codexRolloutReducerPreservesInitialPromptAcrossLaterPrompts() {
        let snapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Start with the island hover behavior.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:05:10.000Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Now make the overlay height fit the content.",
                ]
            ),
        ])

        #expect(snapshot.initialUserPrompt == "Start with the island hover behavior.")
        #expect(snapshot.lastUserPrompt == "Now make the overlay height fit the content.")
    }

    @Test
    func codexRolloutReducerTracksMessageResponsePromptsWithoutInjectedBlocks() {
        let snapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T14:37:27.780Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "# AGENTS.md instructions for /tmp/repo\n\n<INSTRUCTIONS>\nRepository guide\n</INSTRUCTIONS>",
                        ],
                        [
                            "type": "input_text",
                            "text": "<environment_context>\n  <cwd>/tmp/repo</cwd>\n</environment_context>",
                        ],
                    ],
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T14:37:28.346Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "Read this paper https://arxiv.org/html/2603.28052v1, then compare it with the autoresearch implementation.",
                        ],
                    ],
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T14:37:34.441Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "assistant",
                    "content": [
                        [
                            "type": "output_text",
                            "text": "I'll read the paper, find the autoresearch implementation in the repo, then compare the two mechanisms.",
                        ],
                    ],
                ]
            ),
        ])

        #expect(snapshot.initialUserPrompt == "Read this paper https://arxiv.org/html/2603.28052v1, then compare it with the autoresearch implementation.")
        #expect(snapshot.lastUserPrompt == "Read this paper https://arxiv.org/html/2603.28052v1, then compare it with the autoresearch implementation.")
        #expect(snapshot.lastAssistantMessage == "I'll read the paper, find the autoresearch implementation in the repo, then compare the two mechanisms.")
        #expect(snapshot.summary == "I'll read the paper, find the autoresearch implementation in the repo, then compare the two mechanisms.")
    }

    @Test
    func codexRolloutWatcherTracksAppendedLines() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-rollout-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("rollout.jsonl")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try Data().write(to: rolloutURL)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let recorder = EventRecorder()
        let watcher = CodexRolloutWatcher(pollInterval: 0.05)
        watcher.eventHandler = { event in
            Task {
                await recorder.append(event)
            }
        }
        watcher.sync(targets: [
            CodexRolloutWatchTarget(
                sessionID: "codex-session-1",
                transcriptPath: rolloutURL.path
            )
        ])

        try appendRolloutLine(
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.894Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the README.",
                ]
            ),
            to: rolloutURL
        )
        try appendRolloutLine(
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "task_started",
                ]
            ),
            to: rolloutURL
        )
        try appendRolloutLine(
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.200Z",
                type: "response_item",
                payload: [
                    "type": "function_call",
                    "name": "exec_command",
                    "arguments": "{\"cmd\":\"git status -sb\"}",
                ]
            ),
            to: rolloutURL
        )

        try await Task.sleep(for: .milliseconds(200))

        try appendRolloutLine(
            rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "event_msg",
                payload: [
                    "type": "task_complete",
                    "last_agent_message": "Finished the rollout tracking slice.",
                ]
            ),
            to: rolloutURL
        )

        try await Task.sleep(for: .milliseconds(200))
        watcher.stop()

        let events = await recorder.snapshot()
        #expect(events.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.lastUserPrompt == "Inspect the README." }))
        #expect(events.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentTool == "exec_command" }))
        #expect(events.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentCommandPreview == "git status -sb" }))
        #expect(events.contains(where: { $0.trackedSessionCompletion?.summary == "Finished the rollout tracking slice." }))
    }

    /// The app calls this on the main thread for every event it applies.
    @Test
    func startingToWatchALongLogDoesNotHoldUpTheCaller() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notchtune-rollout-long-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("rollout.jsonl")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let filler = rolloutLine(timestamp: "2026-04-02T04:03:45.200Z", type: "response_item", payload: [
            "type": "function_call_output", "output": String(repeating: "x", count: 400),
        ]) + "\n"
        let prompt = rolloutLine(timestamp: "2026-04-02T04:03:44.894Z", type: "event_msg", payload: [
            "type": "user_message", "message": "Inspect the README.",
        ]) + "\n"
        try Data((prompt + String(repeating: filler, count: 10_000)).utf8).write(to: rolloutURL)

        let recorder = EventRecorder()
        let watcher = CodexRolloutWatcher(pollInterval: 60)
        watcher.eventHandler = { event in Task { await recorder.append(event) } }
        let elapsed = ContinuousClock().measure {
            for _ in 0..<5 {
                watcher.sync(targets: [CodexRolloutWatchTarget(sessionID: "long", transcriptPath: rolloutURL.path)])
            }
        }
        #expect(elapsed < .milliseconds(50))

        for _ in 0..<200 {
            if await !recorder.snapshot().isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        watcher.stop()
        #expect(await !recorder.snapshot().isEmpty)
    }

    @Test
    func codexRolloutWatcherBootstrapsPromptMetadataFromHeadWhenTailMissesIt() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-rollout-head-bootstrap-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("rollout.jsonl")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let fillerBeforeLatePrompt = (0..<8).map { index in
            rolloutLine(
                timestamp: String(format: "2026-04-02T14:37:%02d.000Z", 29 + index),
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Filler analysis \(index): \(String(repeating: "segment-", count: 16))",
                ]
            )
        }
        let fillerAfterLatePrompt = (0..<8).map { index in
            rolloutLine(
                timestamp: String(format: "2026-04-02T14:38:%02d.000Z", 10 + index),
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Post-user filler \(index): \(String(repeating: "segment-", count: 16))",
                ]
            )
        }

        let lines = [
            rolloutLine(
                timestamp: "2026-04-02T14:37:27.780Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "# AGENTS.md instructions for /tmp/repo\n\n<INSTRUCTIONS>\nRepository guide\n</INSTRUCTIONS>",
                        ],
                        [
                            "type": "input_text",
                            "text": "<environment_context>\n  <cwd>/tmp/repo</cwd>\n</environment_context>",
                        ],
                    ],
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T14:37:28.346Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "Read this paper https://arxiv.org/html/2603.28052v1, then compare it with the autoresearch implementation.",
                        ],
                    ],
                ]
            ),
        ] + fillerBeforeLatePrompt + [
            rolloutLine(
                timestamp: "2026-04-02T14:38:05.000Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "Compare against the screenshot for the timing, I got it wrong",
                        ],
                    ],
                ]
            ),
        ] + fillerAfterLatePrompt + [
            rolloutLine(
                timestamp: "2026-04-02T14:38:30.000Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "assistant",
                    "content": [
                        [
                            "type": "output_text",
                            "text": "I'll read the paper, find the autoresearch implementation in the repo, then compare the two mechanisms.",
                        ],
                    ],
                ]
            ),
        ]

        try lines.joined(separator: "\n").appending("\n").write(to: rolloutURL, atomically: true, encoding: .utf8)

        let recorder = EventRecorder()
        let watcher = CodexRolloutWatcher(
            pollInterval: 0.05,
            initialReadLimit: 512,
            initialPromptBootstrapLimit: 4_096
        )
        watcher.eventHandler = { event in
            Task {
                await recorder.append(event)
            }
        }
        watcher.sync(targets: [
            CodexRolloutWatchTarget(
                sessionID: "codex-session-head-bootstrap",
                transcriptPath: rolloutURL.path
            )
        ])

        try await Task.sleep(for: .milliseconds(200))
        watcher.stop()

        let events = await recorder.snapshot()
        #expect(events.contains(where: {
            $0.trackedMetadataUpdate?.codexMetadata.initialUserPrompt == "Read this paper https://arxiv.org/html/2603.28052v1, then compare it with the autoresearch implementation."
        }))
        #expect(events.contains(where: {
            $0.trackedMetadataUpdate?.codexMetadata.lastUserPrompt == "Compare against the screenshot for the timing, I got it wrong"
        }))
        #expect(events.contains(where: {
            $0.trackedActivityUpdate?.summary == "I'll read the paper, find the autoresearch implementation in the repo, then compare the two mechanisms."
        }))
    }

    @Test
    func codexRolloutWatcherBootstrapsFromBoundedTailWindow() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-rollout-tail-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("rollout.jsonl")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let oldMessage = String(repeating: "old-", count: 120)
        let oldLine = rolloutLine(
            timestamp: "2026-04-02T04:03:40.000Z",
            type: "event_msg",
            payload: [
                "type": "agent_message",
                "message": oldMessage,
            ]
        )
        let recentLine = rolloutLine(
            timestamp: "2026-04-02T04:03:45.000Z",
            type: "event_msg",
            payload: [
                "type": "agent_message",
                "message": "Tail bootstrap kept the watcher responsive.",
            ]
        )

        try [oldLine, recentLine]
            .joined(separator: "\n")
            .appending("\n")
            .write(to: rolloutURL, atomically: true, encoding: .utf8)

        let recorder = EventRecorder()
        let watcher = CodexRolloutWatcher(pollInterval: 0.05, initialReadLimit: 160)
        watcher.eventHandler = { event in
            Task {
                await recorder.append(event)
            }
        }
        watcher.sync(targets: [
            CodexRolloutWatchTarget(
                sessionID: "codex-session-tail",
                transcriptPath: rolloutURL.path
            )
        ])

        try await Task.sleep(for: .milliseconds(200))
        watcher.stop()

        let events = await recorder.snapshot()
        #expect(events.contains(where: { $0.trackedActivityUpdate?.summary == "Tail bootstrap kept the watcher responsive." }))
        #expect(!events.contains(where: { $0.trackedActivityUpdate?.summary == oldMessage }))
    }

    @Test
    func codexRolloutDiscoveryFindsRecentSessionsFromLocalRollouts() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-\(UUID().uuidString)", isDirectory: true)
        let recentDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let staleDirectoryURL = rootURL.appendingPathComponent("2026/03/30", isDirectory: true)
        let recentRolloutURL = recentDirectoryURL.appendingPathComponent("rollout-recent.jsonl")
        let staleRolloutURL = staleDirectoryURL.appendingPathComponent("rollout-stale.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: recentDirectoryURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staleDirectoryURL, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let recentLines = [
            sessionMetaLine(
                sessionID: "codex-session-1",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/wangruobing/Personal/open-island"
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "response_item",
                payload: [
                    "type": "function_call",
                    "name": "exec_command",
                    "arguments": "{\"cmd\":\"git status -sb\"}",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the local rollout files.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Inspecting the local rollout files.",
                ]
            ),
        ]
        let staleLines = [
            sessionMetaLine(
                sessionID: "codex-session-stale",
                timestamp: "2026-03-30T04:03:44.000Z",
                cwd: "/Users/wangruobing/Personal/old-repo"
            ),
        ]

        try recentLines.joined(separator: "\n").appending("\n").write(to: recentRolloutURL, atomically: true, encoding: .utf8)
        try staleLines.joined(separator: "\n").appending("\n").write(to: staleRolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: recentRolloutURL.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-172_800)], ofItemAtPath: staleRolloutURL.path)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )

        let records = discovery.discoverRecentSessions(now: now)

        #expect(records.count == 1)
        #expect(records.first?.sessionID == "codex-session-1")
        #expect(records.first?.title == "Codex · open-island")
        #expect(records.first?.summary == "Inspecting the local rollout files.")
        #expect(records.first?.phase == .running)
        #expect(
            records.first?.codexMetadata?.transcriptPath.map {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
            } == recentRolloutURL.resolvingSymlinksInPath().path
        )
        #expect(records.first?.codexMetadata?.lastAssistantMessage == "Inspecting the local rollout files.")
        #expect(records.first?.codexMetadata?.lastUserPrompt == "Inspect the local rollout files.")
        #expect(records.first?.codexMetadata?.currentTool == nil)
        #expect(records.first?.codexMetadata?.currentCommandPreview == nil)
        #expect(records.first?.origin == .live)
        #expect(records.first?.attachmentState == .stale)
    }

    @Test
    func codexRolloutDiscoveryStreamsRolloutsLargerThanReadChunk() throws {
        // Pins streaming behavior across read-chunk boundaries. The
        // discovery path used to slurp the whole rollout via
        // `String(contentsOf:)`, which on multi-MB files allocated
        // 2–3× file size every 10s and pushed the app toward swap.
        // The streamed reader must reassemble lines correctly when
        // the meaningful events sit beyond the first 64 KB chunk.
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-stream-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let rolloutURL = rolloutDirectoryURL.appendingPathComponent("rollout-large.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        var lines: [String] = [
            sessionMetaLine(
                sessionID: "codex-session-large",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/wangruobing/Personal/open-island"
            )
        ]
        // Pad with enough no-op `agent_message` lines to push the
        // meaningful events past the 64 KB read-chunk boundary so
        // the streaming loop must span at least two chunks.
        let padding = String(repeating: "x", count: 256)
        for index in 0..<800 {
            lines.append(rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "padding \(index) \(padding)",
                ]
            ))
        }
        lines.append(rolloutLine(
            timestamp: "2026-04-02T04:03:46.000Z",
            type: "event_msg",
            payload: [
                "type": "user_message",
                "message": "Inspect the large rollout.",
            ]
        ))
        lines.append(rolloutLine(
            timestamp: "2026-04-02T04:03:46.500Z",
            type: "event_msg",
            payload: [
                "type": "agent_message",
                "message": "Streamed the large rollout end-to-end.",
            ]
        ))

        let body = lines.joined(separator: "\n").appending("\n")
        try body.write(to: rolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutURL.path)

        // Sanity-check the fixture genuinely exceeds the streaming
        // chunk size, otherwise this test wouldn't prove anything.
        let fileSize = (try FileManager.default.attributesOfItem(atPath: rolloutURL.path)[.size] as? Int) ?? 0
        #expect(fileSize > 64 * 1_024)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )

        let records = discovery.discoverRecentSessions(now: now)

        #expect(records.count == 1)
        #expect(records.first?.sessionID == "codex-session-large")
        #expect(records.first?.summary == "Streamed the large rollout end-to-end.")
        #expect(records.first?.codexMetadata?.lastUserPrompt == "Inspect the large rollout.")
        #expect(records.first?.codexMetadata?.lastAssistantMessage == "Streamed the large rollout end-to-end.")
    }

    /// A long session's log is read at its start (folder, first prompt) and
    /// its end (latest state); what's between them is skipped.
    @Test
    func codexRolloutDiscoveryReadsABigLogsEnds() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-big-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("2026/04/02/rollout-big.jsonl")
        try FileManager.default.createDirectory(at: rolloutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        func message(_ type: String, _ text: String, second: Int) -> String {
            rolloutLine(
                timestamp: String(format: "2026-04-02T04:03:%02d.000Z", second), type: "event_msg",
                payload: ["type": type, "message": text]
            )
        }
        let filler = message("agent_message", String(repeating: "x", count: 100_000), second: 10)
        var lines = [
            sessionMetaLine(sessionID: "codex-session-big", timestamp: "2026-04-02T04:03:00.000Z", cwd: "/tmp/open-island"),
            message("user_message", "First prompt.", second: 1),
        ]
        lines += Array(repeating: filler, count: 30)
        lines.append(message("user_message", "A prompt in the middle.", second: 20))
        lines += Array(repeating: filler, count: 30)
        lines.append(message("user_message", "Latest prompt.", second: 40))
        lines.append(message("agent_message", "Latest reply.", second: 41))
        try lines.joined(separator: "\n").appending("\n").write(to: rolloutURL, atomically: true, encoding: .utf8)
        let size = try #require(try FileManager.default.attributesOfItem(atPath: rolloutURL.path)[.size] as? UInt64)
        #expect(size > CodexRolloutDiscovery.wholeFileReadLimit)

        let record = try #require(CodexRolloutDiscovery(rootURL: rootURL).discoverRecentSessions().first)
        #expect(record.sessionID == "codex-session-big")
        #expect(record.codexMetadata?.initialUserPrompt == "First prompt.")
        #expect(record.codexMetadata?.lastUserPrompt == "Latest prompt.")
        #expect(record.codexMetadata?.lastAssistantMessage == "Latest reply.")
        #expect(record.summary == "Latest reply.")
    }

    /// The start of a big log ends after an earlier turn finished. A turn
    /// that began in the skipped part must not take that turn's "finished".
    @Test
    func codexRolloutDiscoveryTellsALongTurnFromAFinishedOne() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-long-turn-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("2026/04/02/rollout-long-turn.jsonl")
        try FileManager.default.createDirectory(at: rolloutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        func event(_ payload: [String: Any], second: Int) -> String {
            rolloutLine(timestamp: String(format: "2026-04-02T04:03:%02d.000Z", second), type: "event_msg", payload: payload)
        }
        func record(endingWith last: [String]) throws -> CodexTrackedSessionRecord {
            let filler = event(["type": "token_count", "note": String(repeating: "x", count: 100_000)], second: 10)
            var lines = [
                sessionMetaLine(sessionID: "codex-session-long-turn", timestamp: "2026-04-02T04:03:00.000Z", cwd: "/tmp/open-island"),
                event(["type": "user_message", "message": "First prompt."], second: 1),
                event(["type": "task_complete", "last_agent_message": "First reply."], second: 2),
            ]
            lines += Array(repeating: filler, count: 20)
            lines.append(event(["type": "task_started"], second: 20))
            lines.append(event(["type": "user_message", "message": "Second prompt."], second: 21))
            lines += Array(repeating: filler, count: 30)
            try (lines + last).joined(separator: "\n").appending("\n").write(to: rolloutURL, atomically: true, encoding: .utf8)
            return try #require(CodexRolloutDiscovery(rootURL: rootURL).discoverRecentSessions().first)
        }

        let command = event(["type": "exec_command_begin", "call_id": "1", "command": ["swift", "build"]], second: 40)
        let working = try record(endingWith: [command])
        #expect(working.phase == .running)
        #expect(working.summary == "Running command.")
        #expect(working.codexMetadata?.currentTool == "exec_command")
        #expect(working.codexMetadata?.initialUserPrompt == "First prompt.")
        #expect(working.codexMetadata?.lastUserPrompt == nil, "the finished turn's prompt isn't this one's")

        let finished = try record(endingWith: [command, event(["type": "task_complete", "last_agent_message": "Second reply."], second: 41)])
        #expect(finished.phase == .completed)
        #expect(finished.summary == "Second reply.")

        // Nothing in the end says otherwise: still what the start said.
        #expect(try record(endingWith: []).phase == .completed)
    }

    @Test
    func codexRolloutDiscoveryHandlesTrailingLineWithoutNewline() throws {
        // A rollout written by Codex while the process is mid-flush
        // can land on disk without a trailing newline. The streamed
        // reader must still surface the final line's content rather
        // than dropping it.
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-trailing-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let rolloutURL = rolloutDirectoryURL.appendingPathComponent("rollout-trailing.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let lines = [
            sessionMetaLine(
                sessionID: "codex-session-trailing",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/wangruobing/Personal/open-island"
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Final line without newline.",
                ]
            ),
        ]

        // Deliberately omit the trailing "\n".
        try lines.joined(separator: "\n").write(to: rolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutURL.path)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )

        let records = discovery.discoverRecentSessions(now: now)

        #expect(records.count == 1)
        #expect(records.first?.sessionID == "codex-session-trailing")
        #expect(records.first?.codexMetadata?.lastAssistantMessage == "Final line without newline.")
    }
}

private actor EventRecorder {
    private var events: [AgentEvent] = []

    func append(_ event: AgentEvent) {
        events.append(event)
    }

    func snapshot() -> [AgentEvent] {
        events
    }
}

private func appendRolloutLine(_ line: String, to fileURL: URL) throws {
    guard let data = "\(line)\n".data(using: .utf8) else {
        return
    }

    let handle = try FileHandle(forWritingTo: fileURL)
    defer {
        try? handle.close()
    }

    try handle.seekToEnd()
    try handle.write(contentsOf: data)
}

private func rolloutLine(
    timestamp: String,
    type: String,
    payload: [String: Any]
) -> String {
    let object: [String: Any] = [
        "timestamp": timestamp,
        "type": type,
        "payload": payload,
    ]
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
}

private func sessionMetaLine(
    sessionID: String,
    timestamp: String,
    cwd: String
) -> String {
    rolloutLine(
        timestamp: timestamp,
        type: "session_meta",
        payload: [
            "id": sessionID,
            "timestamp": timestamp,
            "cwd": cwd,
            "originator": "codex-tui",
            "source": "cli",
        ]
    )
}

private extension AgentEvent {
    var trackedActivityUpdate: SessionActivityUpdated? {
        if case let .activityUpdated(payload) = self {
            payload
        } else {
            nil
        }
    }

    var trackedSessionCompletion: SessionCompleted? {
        if case let .sessionCompleted(payload) = self {
            payload
        } else {
            nil
        }
    }

    var trackedMetadataUpdate: SessionMetadataUpdated? {
        if case let .sessionMetadataUpdated(payload) = self {
            payload
        } else {
            nil
        }
    }
}
