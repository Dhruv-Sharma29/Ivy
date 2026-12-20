# Capability map: Ivy (macOS assistant)

Reviewed 2026-12-19 against `main`. This lists what exists in source, where it lives, and how it has
been checked. It is not a plan. Planned and unbuilt work is in the [roadmap status](docs/roadmap/README.md);
test evidence per build is in the [verification index](docs/verification/README.md).

"Offline tests" means `swift test` with fakes for the network, microphone, Keychain, permissions and
other apps. It is not hardware acceptance. No item below is marked verified on hardware unless a
note says so.

Paths in the Where column are relative to `Sources/`, except paths starting with `Tests/` or `scripts/`, which are relative to the repository root.

| Area | What exists | Where | Checked by |
|---|---|---|---|
| Chat | Gemini REST client (`gemini-3.8-flash`), turn loop with function calling, retries and quota handling | `IvyCore/Services/GeminiClient.swift`, `IvyCore/Brain/IvyBrain.swift` | Offline tests |
| Model boundary | `ModelProvider` protocol with a Gemini adapter; chat, task planning and desktop decisions use it | `IvyCore/Services/ModelProvider.swift` | Offline tests; no second real provider exists |
| Tools | v1.0 tools `open_app`, `run_applescript`, `calendar_event`, `file_op`, `run_shell`; 14 macOS tools (`notify`, `clipboard`, `system_settings`, `volume_brightness`, `network_bluetooth`, `window`, `screenshot`, `finder`, `file_search`, `media`, `reminders`, `notes`, `contacts`, `mail`); `point_at`, `schedule_followup`, `remember`, `enable_tools` | `IvyCore/Tools/`; `point_at` is `PointAtTool` in `IvyCore/Companion/Companion.swift` | Offline tests; most macOS tools not run on a real Mac (Phase 11 status) |
| Safety gate | Argument validation, per-call risk classification (risky unless declared safe), explicit approval for risky calls | `IvyCore/Tools/SafetyGate.swift`, `ToolDispatcher.swift`, `ToolSupport.swift` | Offline tests |
| Approvals UI | Detailed sheet in the workspace; compact card on the companion that approves only a short detail it shows whole, otherwise offers Review | `Ivy/Views/ConfirmationSheetView.swift`, `Ivy/Companion/CompanionApproval.swift` | Offline and native render tests; physical click checks pending |
| Live voice | Gemini Live (`models/gemini-3.8-live`, voice `en-us-tavi`), push-to-talk (⌘⇧Space or ⌃⌥⌘Space) with explicit activity markers, reply interruption, bounded reply deadlines | `IvyCore/Live/` | Offline tests and one synthetic-audio provider run; microphone, AirPods and cross-app keyboard checks pending |
| Wake word | "Hey Ivy" idle listener using `SFSpeechRecognizer`; off unless enabled | `IvyCore/Live/WakeWordListener.swift`, `WakeWordDetectorProtocol.swift` (the `SFSpeechRecognizer` detector), `WakeWordController.swift` | Offline tests; real microphone pending |
| Read aloud | Optional ElevenLabs text-to-speech, separate from Live voice | `IvyCore/Speech/` | Offline tests |
| Conversations | Schema-versioned store, library, search, titles, context compaction, Markdown/JSON export | `IvyCore/Persistence/ConversationStore.swift`, `ConversationLibrary.swift`, `IvyCore/Brain/ConversationContext.swift` | Offline tests |
| Personalization | Profile (personality, answer length, about me, custom instructions), typed `/` shortcuts | `IvyCore/Personalization/`, `Ivy/Views/PersonalizationPanel.swift` | Offline tests |
| Memory | Facts about the owner's projects, people, goals and preferences, each with its origin (chat card and conversation, voice, Settings, or moved from the old learned preferences). Stored only from an approved `remember` card (always asks; never grantable; tasks may not call it; routines can't produce it; the compact companion card can't approve it) or typed in Settings; profile imports bring none. Every write path refuses multi-line, hidden-character, fence-marker and sensitive-looking text. Every fact goes into every chat request (rebuilt for each request, also within a turn) and the next voice session, fenced as data, at most 100 facts of 200 characters. A `remember` tool note keeps only the kind. Settings › Personalization › Memory lists, edits, deletes, deletes all, adds and exports. An edit or delete ends an open voice session. Not sent with planning, briefings, titles, summaries or computer control | `IvyCore/Memory/`, `IvyCore/Tools/RememberTool.swift`, `Ivy/Views/MemorySection.swift` | Offline tests and render tests; no click-level UI tests. Threats: [threat model](docs/THREAT-MODEL.md) T13 |
| Proactive | Reminders, follow-ups, calendar heads-up, daily briefing, quiet hours, login item. Notifications only; triggers never run tools | `IvyCore/Proactive/` | Offline tests with a virtual clock |
| Screen and files | Explicit window/region/display capture, excluded apps, on-device OCR with secret masking, image/PDF attachments, EXIF stripping | `IvyCore/Vision/` | Offline tests; real capture permission checks pending |
| Tasks | Planner, plan validator, sequential executor with per-step approval, Stop, budgets, saved history, follow-ups | `IvyCore/Agent/`, `Ivy/MainWindow/TasksWorkspaceView.swift` | Offline tests |
| Developer tools | Workspaces; `git_read`, `git_write`, `git_remote`, `code_search`, `project_run`, `log_analyze`, `github` | `IvyCore/Developer/` | Offline tests |
| Computer control | `ui_*` input primitives (never declared to chat or voice), session scopes, accessibility observation, decision provider, coordinator wired into the app environment, floating control panel (`ComputerControlFloatingPanel`), takeover monitor. Started with `/desktop <bundle id> <goal>` in chat or the command bar. Stopped with the panel, Escape twice or Control-Option-Command-Period. Threats: [threat model](docs/THREAT-MODEL.md) | `IvyCore/ComputerControl/`, `IvyCore/Tools/ComputerControlTools.swift`, `Ivy/ComputerControl/`, `IvyCore/Persistence/IvyAppEnvironment.swift` | Offline tests only. Real-app acceptance pending ([hardware checklist](docs/verification/hardware-checklist.md)) |
| Graduated trust | Approval cards can offer "Allow for this session" (ends at quit or after 8 hours) or "Always allow" for an allowlist of categories (calendar events, reminders, new notes, mail drafts, window moves, Wi-Fi on, git stage/unstage); everything else always asks. Grants are listed and revoked in Settings › Permissions, logged, and marked in the activity feed. Voice always asks | `IvyCore/Trust/`, `IvyCore/Tools/SafetyGate.swift`, `Ivy/Views/TrustSettingsSection.swift` | Offline tests; card buttons not exercised by UI tests. Threats: [threat model](docs/THREAT-MODEL.md) T11 |
| Email (read-only) | `mail_inbox` answers a question such as "What needs my reply today?" from the Apple Mail inbox (AppleScript run by `osascript` with a 25-second deadline; no account sign-in or tokens): the 30 newest messages at most, since midnight or in the last 1-168 hours; sender, subject, date, read and replied state and a 500-character snippet, cleaned, with links and one-time codes removed. The messages go only to a separate Gemini request with no tools, fenced by a random boundary; chat gets only that reader's capped, cleaned answer, and any tool call later in that turn is refused. Always asks on the full card; never grantable; tasks and routines can't call it; voice can propose it. `mail` no longer searches the inbox | `IvyCore/Tools/MailInboxTool.swift` | Offline tests with synthetic mail; not run against a real inbox. Threats: [threat model](docs/THREAT-MODEL.md) T14 |
| Routines | The Morning briefing as a routine: owner-picked steps (chosen calendars, Apple reminders due today, what is waiting), on a daily or weekday schedule, summarized by one tool-less model call and delivered like the old briefing. Only read-only calls run unattended; anything else waits in "Waiting for you" for Review on the normal card. Run history of the last 30 runs | `IvyCore/Routines/`, `IvyCore/Proactive/ProactiveEngine.swift`, `Ivy/Views/RoutineSection.swift` | Offline tests; a week of unattended daily runs not yet observed. Threats: [threat model](docs/THREAT-MODEL.md) T12 |
| Companion | Draggable on-screen character, state display, captions, idle animations, compact approvals; default launch surface | `Ivy/Companion/`, `IvyCore/Companion/` | Offline and native render tests; real dragging pending |
| Workspace UI | Main window (Home, Chat, Library, Tasks), Settings window (9 panes), command bar (⌃⌥⌘K), onboarding, screen annotation overlay | `Ivy/MainWindow/`, `Ivy/Views/`, `Ivy/Companion/CommandBar.swift`, `Ivy/Companion/AnnotationOverlay.swift` | Native render tests |
| Credentials and data | Keychain credentials, permission status with Settings links, quarantine of corrupt files, diagnostics export, pre-upgrade data backup | `IvyCore/Security/`, `IvyCore/Persistence/` | Offline tests |
| Evaluations | Eight versioned offline chat/tool fixtures and a JSON report | `Tests/IvyTests/Phase21TaskEvaluationTests.swift`, `scripts/run-task-evaluations.sh` | Offline only; no live-model comparison |
| Packaging | Release build, signing (Developer ID, Apple Development or ad hoc), DMG with checksum | `scripts/package-release.sh`, `scripts/run-ivy-app.sh` | Local DMG builds; not notarized. `dist/release-v1.1.0/Ivy-1.1.0.dmg` (2026-12-19) is Apple Development-signed; `dist/Ivy-1.1.0.dmg` (2026-10-08) is the older ad-hoc build |

## Known gaps in source

- `Ivy/Views/IvyPopoverView.swift` is not referenced by any other file. It is dead code.
- `control_app` (a model-callable way to start computer control) exists in
  `IvyCore/Tools/ComputerControlTools.swift` but is only constructed in tests. It is not registered in the app,
  so voice cannot start computer control.

## Not in source

Routines that run any tool (routines run only fixed, read-only steps; anything risky waits for Review), per-category trust levels, external connectors with their own account sign-in (email is read only through Apple Mail),
a general floating task panel (only the computer-control floating panel, `ComputerControlFloatingPanel`
in `Ivy/ComputerControl/ComputerControlPanel.swift`, exists), the generated-file gallery, the usage dashboard and an own-model adapter.
See the [roadmap status](docs/roadmap/README.md).
