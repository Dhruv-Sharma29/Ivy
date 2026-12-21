# Ivy v1.1 Roadmap

Current source audit and prioritized backlog: [remaining work](../remaining.md). Historical phase checklists may predate the desktop UI and later integration fixes.

## Status on 2026-12-19

Checked against source on `main`; rechecked 2026-12-20 for graduated trust, routines, memory and read-only email. "Built" means the code exists and has offline tests. It does not
mean checked on hardware; see the [verification index](../../verification/README.md). "Planned" and "not planned"
record the owner's planned work as of 2026-12-19. A phase file marked "not planned" is kept as a record.

| Phase | Status | Evidence | Plan |
|---|---|---|---|
| 1–7 v1.0 core | Built | Tag `v1.0.0` (2026-09-29); `Tests/IvyTests/Phase2*`–`Phase7*` | Done |
| 8 [Hardening](phase-08-production-hardening.md) | Partly built | Reconnect, quota, storage recovery and diagnostics done; Instruments leak runs not done; memory after a Live session ~175 MB against a 100 MB budget | Instruments audit planned |
| 9 [Conversations](phase-09-smarter-conversations.md) | Built | All nine slices in the phase status table; `Phase9ConversationTests.swift`. Manual checklist only partly run | Done |
| 10 [Voice](phase-10-advanced-voice.md) | Partly built | Level meter, sleep/wake and voice commands done; turn-taking, barge-in and wake tuning partial; device picker not started. PTT activity markers were added later (build 22). No Phase 10 acceptance item was run on a real microphone | Hardware checks planned; other gaps not planned |
| 11 [macOS tools](phase-11-macos-tools.md) | Built | 14 tools in `ToolRegistry.standardRegistry()`; `Phase11ToolsTests.swift`. Most tools never run on a real Mac | Done |
| 12 [Proactive](phase-12-proactive-ivy.md) | Built except Focus | All slices done except macOS Focus filtering | Focus not planned |
| 13 [Personalization](phase-13-personalization.md) | Partly built | Profile, personality, learned preferences done; spoken shortcuts, shortcut hotkeys and per-chat personality not built | Memory moved to 21.7 (built); other gaps not planned |
| 14 [Vision](phase-14-vision-screen-intelligence.md) | Partly built | Capture, OCR masking, attachments, PDFs done; region selector uses the system tool and a temp file; spoken "look at this" not built | Gaps not planned |
| 15 [Agentic](phase-15-agentic-workflows.md) | Partly built | Planner, executor, per-step approval, Stop, history done; scoped allow-rules (15.9) and voice-spawned tasks (15.10) not built | 15.9 replaced by graduated trust (built, see below); 15.10 not planned |
| 16 [Developer mode](phase-16-developer-mode.md) | Built with gaps | Seven developer tools in `IvyCore/Developer/`; no output streaming, editor inference or non-git search | Gaps not planned |
| 17 [UI/UX 2.0](phase-17-ui-ux-2.md) | Built with gaps | Main window, companion, command bar, Settings, onboarding in `Sources/Ivy`; 17a.1 snapshot tests, 17c.3 error-copy review and 17c.5 VoiceOver walkthrough partly done; 17a.6 slim popover not done on purpose, and `IvyPopoverView.swift` is now unreferenced | To be replaced by a planned UI rebuild |
| 18 [Release](phase-18-final-integration.md) | Partly built | `dist/release-v1.1.0/Ivy-1.1.0.dmg` (2026-12-19) is 1.1.0 (24), development-signed; the older `dist/Ivy-1.1.0.dmg` (2026-10-08) is the ad-hoc build; no v1.1.0 GitHub release; upgrade, rollback, security and performance sign-off open | Release publish deferred; not notarized; release signing identity not decided (see the [hardware checklist](../../verification/hardware-checklist.md)) |
| 19 [Computer control](phase-19-computer-control.md) | Partly built | Coordinator wired into `IvyAppEnvironment` (2026-12-19); offline tests only; real-app acceptance not run; voice entry (`control_app`) not registered | Planned (21.5) |
| 20 [Assistant workspace](phase-20-assistant-workspace.md) | Partly built | Routines (20.3, the Morning briefing as fixed read-only steps) and the read-only email connector from 20.8 are built, with offline tests only. No general task-panel or file-gallery code in source (the computer-control floating panel exists, see Phase 19); see items below | 20.3 and the read-only email connector from 20.8 built; 20.1 and 20.2 planned as 21.4 and 21.6; rest not planned or dropped |
| 21 [Model readiness](phase-21-model-readiness.md) | Partly built | 21.1a, 21.2a, 21.3a and 21.7 done (`Phase21ModelProviderTests.swift`, `Phase21TaskEvaluationTests.swift`, memory tests); 21.5 wired, offline only | Planned; see items below |
| New: per-category trust levels (graduated trust) | Built (2026-12-19) | `IvyCore/Trust/`: always ask, allow for this session, always allow, for an allowlist of categories; offline tests only; card buttons not exercised by UI tests | Done |
| New: UI rebuild that consolidates the workspace, command bar and settings | Not built | Branch `ui-v2` has no commits beyond `main` | Planned |

### Phase 20 items

| Item | Status | Plan |
|---|---|---|
| 20.1 Floating task panel | Not built (only the computer-control floating panel exists) | Planned as 21.4 |
| 20.2 Generated-file gallery | Not built | Planned as 21.6 |
| 20.3 Recurring tasks (routines) | Built (2026-12-20) | The Morning briefing as a routine of fixed, read-only steps; risky calls wait for Review. Offline tests; a week of unattended runs not yet observed |
| 20.4 Screen-aware dictation | Not built | Not planned |
| 20.5 Specialist assistants | Not built | Not planned |
| 20.6 Notch/menu-bar overview | Not built | Not planned |
| 20.7 Walkthroughs | Not built | Not planned |
| 20.8 Connectors and accounts | Partly built (2026-12-20) | Read-only Apple Mail inbox reader (`mail_inbox`) built with offline tests; not yet checked on a real inbox. No account sign-in; multiple accounts not planned |
| 20.9 Goal interview | Not built | Not planned |
| 20.10 Daily suggestions | Not built | Not planned |
| 20.11 Concurrent work | Not built | Not planned |
| 20.12 Hover/circle selection | Dropped 2026-10-05 | Removed from source and scope |
| 20.13 Screen drawing | Not built (rectangle highlight and arrow exist via `point_at`) | Not planned |
| 20.14 Companion-anchored arrows | Not built | Not planned |
| 20.15 Native polish | Ongoing rule, not a deliverable | Accessibility parity is a rule of the UI rebuild |

### Phase 21 items

| Item | Status | Plan |
|---|---|---|
| 21.1a Companion top edge | Built (build 24) | Done; real dragging still a manual check |
| 21.1b Voice and device acceptance | Not run | Planned ([hardware checklist](../../verification/hardware-checklist.md)) |
| 21.2a Model boundary | Built | Done |
| 21.2b Own-model adapter | Not built | Waits for the model's API |
| 21.3a Offline evaluations | Built | Done |
| 21.3b Live and real-app evaluations | Not built | Planned |
| 21.4 Floating task panel | Not built (only the computer-control floating panel exists) | Planned |
| 21.5 Computer control | Wired in source, offline tests only | Real-app acceptance planned |
| 21.6 Generated files | Not built | Planned |
| 21.7 Memory controls | Built (D3): facts with provenance, approval card or Settings only, inspect/edit/delete in Settings, old preferences moved in. Per-assistant sharing not built (there is one assistant) | Offline tests only; per-assistant sharing waits for a second assistant |
| 21.8 Usage dashboard | Not built | Planned |
| 21.9 Reviewed examples | Not built | Planned |

## Original v1.1 plan (2026-10, kept as a record)

Everything below this heading is historical. Where it disagrees with the status table above, the table is current.

New delivery priority: [Phase 21 — Reliability and model readiness](phase-21-model-readiness.md)
orders voice acceptance, replaceable model support, evaluations, the floating task panel, production
computer control, generated files, memory controls, usage diagnostics and reviewed training examples.
The companion upper drag-limit fix starts the reliability slice; the other slices remain planned.

Planned next capabilities: [Phase 19 — Computer Control](phase-19-computer-control.md) and
[Phase 20 — Assistant Workspace](phase-20-assistant-workspace.md). Together they cover Mac input,
adaptive tasks, a floating panel, generated files, routines, screen-aware dictation, goal interviews,
specialist memory, concurrent work, daily suggestions, explanatory screen drawing, anchored companion
arrows, a compact overview, tracked walkthroughs and multi-account connectors. Phase 20 provides the
complete capability matrix, fourteen active workstreams (20.12 cancelled) and combined build order. These features are planned,
not shipped; the first milestone is reviewed Calculator/TextEdit control with a shared floating panel.

v1.0 (Phases 1–7) shipped the core: menu-bar chat on Gemini REST, five SafetyGate-guarded macOS tools,
ElevenLabs TTS, Gemini Live voice (Kore in v1.0; Tavi since v1.1 build 21) with "Hey Ivy" barge-in and idle wake, ⌃⌥Space push-to-talk (⌘⇧Space until 2026-12-20),
Keychain credentials, persisted settings/history and hardened-runtime packaging. Since 2026-12-19 the
friend-testing package `dist/release-v1.1.0/Ivy-1.1.0.dmg` is signed with a development identity;
`dist/Ivy-1.1.0.dmg` and earlier builds were ad hoc. Neither is notarized.

v1.1 turns Ivy from a capable menu-bar utility into a real Mac companion app: reliable, context-aware,
screen-aware, agentic, and with a proper app window of its own.

| Phase | Plan | One-line goal |
|---|---|---|
| 8 | [Production Hardening](phase-08-production-hardening.md) | Nothing Ivy does today should fail silently, leak resources, or need a relaunch to recover. |
| 9 | [Smarter Conversations](phase-09-smarter-conversations.md) | Many conversations, searchable and organised, with context that stays sharp over long chats. |
| 10 | [Advanced Voice](phase-10-advanced-voice.md) | Voice that feels like talking to a person: fast, interruptible, resilient. |
| 11 | [Expanded macOS Tools](phase-11-macos-tools.md) | A broad, safe native toolset behind the same validation → SafetyGate pipeline. |
| 12 | [Proactive Ivy](phase-12-proactive-ivy.md) | Opt-in reminders, briefings and follow-ups — Ivy speaks first, but never acts alone. |
| 13 | [Personalization](phase-13-personalization.md) | Ivy adapts to you (tone, length, shortcuts) without storing anything sensitive. |
| 14 | [Vision & Screen Intelligence](phase-14-vision-screen-intelligence.md) | "What am I looking at?" — screenshots, regions, OCR, images, PDFs; on hotkey only. |
| 15 | [Agentic Workflows](phase-15-agentic-workflows.md) | Multi-step tasks with a plan, checkpoints, verification and recovery. |
| 16 | [Developer Mode](phase-16-developer-mode.md) | Git, builds, tests, logs, PRs — a project-aware pair programmer. |
| 17 | [UI/UX 2.0](phase-17-ui-ux-2.md) | A native Ivy workspace: chat window, sidebar, on-screen companion and onboarding. |
| 18 | [Final Integration & Release](phase-18-final-integration.md) | Regression, audits, signed/notarized v1.1.0, changelog, tag. |

## Planned extensions after the current release

| Phase | Plan | Goal | Status |
| --- | --- | --- | --- |
| 19 | [Computer Control](phase-19-computer-control.md) | Scoped Mac clicking/typing, adaptive execution, verification and cancellation. | Wired into the app in source (2026-12-19); offline tests only; real-app acceptance pending |
| 20 | [Assistant Workspace](phase-20-assistant-workspace.md) | Fourteen active workstreams covering personal assistants, concurrent work, screen guidance and connected task UI; 20.12 cancelled. | Historical (2026-10). Current scope: see the Phase 20 items table above |

Phase 19 source components and fixture tests exist. Since 2026-12-19 the app environment builds a
desktop coordinator and injects it into the task engine. Offline evaluations do not establish working
control of real apps. Phase 20's floating Pointer and hover/circle selection were removed on 2026-10-05;
push-to-talk is voice-only. Explicit screen attachments, annotation arrows and the companion remain.
As of 2026-12-19 most workspace additions, including the notch overview, are not planned (see the table above). Phase numbering does not assign a release version. New surfaces follow [Ivy's own interface requirement](phase-20-assistant-workspace.md#ivys-own-interface--design-requirement).

## Recommended order

Numbering is kept as agreed, but a few dependencies shape the build order:

```text
8 Hardening ──► 9 Conversations ──► 17a App shell (window + sidebar) ──► 10 Voice
                                                 │
                                                 ├──► 11 Tools ──► 16 Developer Mode
                                                 ├──► 13 Personalization
                                                 ├──► 14 Vision ──► 17b On-screen companion
                                                 └──► 15 Agentic ──► 12 Proactive
                                                                        │
                                              17c Polish & onboarding ◄─┘ ──► 18 Release
```

- **Phase 17 is split** into 17a (app shell: main window, conversation sidebar — built right after Phase 9 so
  every later phase has a place to put its UI), 17b (the on-screen companion, after Phase 14), and 17c
  (onboarding, animation, accessibility polish, last).
- **Phase 15 before 12**: proactive features reuse the task engine and its approval checkpoints.
- **Phase 11 before 16**: developer tools are specialised Phase 11 tools.

## Invariants every phase must keep

1. **SafetyGate is authoritative.** Every tool call: Gemini → argument validation → safety classification →
   SafetyGate → explicit user confirmation if risky (or a standing grant the owner clicked earlier for an allowlisted category) → execution → result → Gemini. Natural language, voice,
   macros, plans, schedules and personalization can never approve a risky action.
2. **Tavi stays the locked Live voice** (`models/gemini-3.8-live`). ElevenLabs stays for TTS.
3. **Privacy by default.** Microphone, screen and background features are opt-in, visibly indicated, and
   on-device wherever possible. Screenshots and audio are never persisted.
4. **Secrets live only in the Keychain.** Never in settings, history, logs, exports, prompts or files.
5. **Swift 6 strict concurrency, zero warnings, no new SPM dependencies without asking first** (SPEC §11).
6. **Deterministic tests.** No real network, microphone, Keychain, TCC or clock in unit tests; poll with
   timeouts instead of fixed sleeps. Full suite < 60 s (CONSTRAINTS.md).
7. **Nothing starts on launch** (mic, Live, screen capture, tools, speech) unless the user opted into it.

## How each phase runs

```text
Claude  → implementation (incremental slices, tests with each slice)
AGY     → test-driven-development (independent tests against the plan's acceptance criteria)
You     → manual test (each plan ends with a checklist)
AGY     → code-review-and-quality
```

Every plan follows the same shape: goal, baseline, scope, design, work breakdown (slices with acceptance
criteria), safety/privacy, testing, risks, exit criteria, manual checklist.

## Hardening follow-ups after Phase 12 (2026-10-01)

Found in a full code review; tests in `Tests/IvyTests/HardeningFollowUpTests.swift`.

| Fix | Where |
|---|---|
| Tools are **risky unless they declare otherwise** (the protocol default used to be safe) | `Tools/IvyTool.swift` |
| `file_op` refuses credential files (`.netrc`, `.git-credentials`, `.npmrc`, `.docker`, `.kube`, `.config/gh`, `.env`, …), shell history and private app data (cookies, Safari, Messages, Mail, browser profiles, Ivy's own data). Contents are not redacted on read, so a read-edit-write never destroys a real secret | `ToolValidation.prohibitedPathSegments` |
| Live: several tool calls in one turn are **queued**, each with its own card (the first used to be denied silently); the server's `toolCallCancellation` denies a waiting card and skips queued calls | `GeminiLiveVoiceCoordinator`, `LiveEvent.toolCallCancelled` |
| `run_shell`: output is collected asynchronously; a timeout kills the **whole process tree** (libproc); a background child holding the pipes no longer hangs the call | `SystemShellExecutor` |
| REST Gemini key is sent in the `x-goog-api-key` header only, never in the URL | `URLSessionGeminiClient` |
| Deleting the conversation from the header asks first | `IvyPopoverView` |

Fixed in the 2026-10-03 integration batch: HTTP 400 now reports `invalidRequest` unless Google identifies an invalid key. Offline tests still use 400 as a generic request failure, without recommending credential replacement.

Known follow-up: AppleScript still runs on the main actor (`NSAppleScript` isn't thread-safe; moving it means an `osascript` process).
