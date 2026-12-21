# Verification index

Compiled 2026-12-19. One row per verification note. Claims are taken from each note as written;
nothing here was re-run. Notes stay where they are in `docs/history/build-notes/`.

How to read the "How" column:

- **Offline**: `swift test` with fake network, audio, hotkey, Keychain and permission services.
- **Native render**: offscreen SwiftUI/AppKit rendering checked in tests or by looking at previews.
- **Provider run**: one scripted request to Google's live service with synthetic input, no microphone.
- **Manual (Mac)**: a step run on the development Mac outside the test suite, as the note describes it.
- **Owner-reported**: the owner ran it and reported the result.
- **Lead-checked**: checked by the lead developer session on the development Mac, as recorded in the note.

None of these is the hardware acceptance in the [hardware checklist](hardware-checklist.md). As of
2026-12-20 every row in that checklist is "not run".

Latest full offline run: 2026-12-20, `swift test --skip-build` after `swift build --build-tests`, no failures. The
runner printed "1536 tests in 208 suites" (core) and "71 tests in 12 suites" (UI). Offline only.

| Note | Build / feature | What was verified | How | Still manual or pending |
|---|---|---|---|---|
| [ui-refresh](../history/build-notes/ui-refresh.md) | Build 2 (2026-10-04, historical): UI refresh, compact companion approval, retired floating pointer | 1,182 core + 20–24 UI tests; layout and approval routing fixtures; strict build | Offline, native render (solid-surface previews) | Real glass appearance in the app; real provider and hardware flows |
| [pointer-removal](../history/build-notes/pointer-removal.md) | Build 2 (2026-10-05): Pointer removed; PTT shortcut routed at the dispatcher | 1,315 tests; in-process Carbon notification regression; 28/28 changed lines covered | Offline | Hold ⌘⇧Space over another app; check the mic closes on release |
| [screen-questions](../history/build-notes/screen-questions.md) | Retired 2026-10-05 | Nothing; points to pointer-removal | n/a | n/a |
| [package-refresh](../history/build-notes/package-refresh.md) | Build 2 repackage (docs only) | 1,315 tests; release build; signature and DMG checks; same executable hash | Offline, packaging checks | Physical PTT, screen guidance, second-Mac install |
| [ptt-shortcut-recovery](../history/build-notes/ptt-shortcut-recovery.md) | Build 3: shortcut picker, exclusive registration, conflict feedback | 1,319 tests; two-process registration probe (no key events, no audio) | Offline, native probe | Held shortcut over another app; mic release; Stop and silent press |
| [ptt-startup-recovery](../history/build-notes/ptt-startup-recovery.md) | Build 4: PTT not cancelled by an unobserved key state | 1,322 tests; native Carbon notification tests | Offline | Physical cross-app keyboard and mic; whether the reported failure was an app exit is unconfirmed |
| [task-panel-flow](../history/build-notes/task-panel-flow.md) | Build 5: task conversations and flow diagram | 1,329 tests; render checks at narrow/wide, light/dark | Offline, native render | Live provider execution; physical keyboard/mic |
| [app-name-resolution](../history/build-notes/app-name-resolution.md) | Build 6: "VS Code" aliases | Fixture-bundle tests; lookup on the real Mac resolved VS Code; a launch probe through the production resolver opened it | Offline, manual (Mac) | A fresh Gemini voice turn asking to open VS Code |
| [companion-idle-animation](../history/build-notes/companion-idle-animation.md) | Build 7: phone/laptop idle animations (dance later removed) | 1,335 tests; all frames load; 96-point sprites rendered light/dark | Offline, native render | Not stated; seeing it in the app is a "Try it" step |
| [chat-feed-ordering](../history/build-notes/chat-feed-ordering.md) | Build 8: tool cards placed under their request | 1,341 tests; late-transcript fixtures; installed app replaced and confirmed running from `/Applications` | Offline, native render, manual (Mac) install | Physical voice delivery |
| [companion-dance-removal](../history/build-notes/companion-dance-removal.md) | Build 9: dance removed | 1,341 tests; installed app replaced and reopened | Offline, native render, manual (Mac) install | Not stated |
| [companion-blush-animation](../history/build-notes/companion-blush-animation.md) | Builds 10–11: blush idle moment | 1,341 tests (1,345 combined in build 11); frames rendered light/dark | Offline, native render | Not stated; seeing it in the app is a "Try it" step |
| [ptt-interrupt-reply](../history/build-notes/ptt-interrupt-reply.md) | Build 11: a new hold interrupts the reply | 1,345 tests with mock audio, socket and hotkey; installed build 11 | Offline, manual (Mac) install | Physical cross-app keyboard, mic, speaker latency, permissions |
| [background-companion](../history/build-notes/background-companion.md) | Build 12: Work in Background | 1,349 tests; hide/close lifecycle fixtures; approved two-step task runs while hidden; build 12 installed in `/Applications` with matching signature (the running build-11 session was not relaunched) | Offline, manual (Mac) install | Physical workspace/companion handoff and mic (Mac was locked) |
| [new-task-drafting](../history/build-notes/new-task-drafting.md) | Build 13: draft a new task while busy | 1,350 tests; New task enabled during a mock voice session | Offline, native render | Physical click and mic check |
| [voice-settings-refresh](../history/build-notes/voice-settings-refresh.md) | Build 14: voice preference cards | 1,351 tests; previews at two widths, light/dark, increased contrast | Offline, native render | Physical click, keyboard and mic |
| [companion-text-refresh](../history/build-notes/companion-text-refresh.md) | Build 15: companion approval, caption and status text | 1,351 tests; approval and caption galleries | Offline, native render | Physical click, keyboard and mic (Mac was locked) |
| [app-approval-details](../history/build-notes/app-approval-details.md) | Build 16: detailed approval sheet in the workspace | 1,351 tests; sheet previews light/dark; companion images unchanged | Offline, native render | Physical check of the installed app (Mac was locked) |
| [voice-reply-recovery](../history/build-notes/voice-reply-recovery.md) | Build 17: 8 s / 15 s voice reply deadlines | 1,361 tests; ten regression cases with a controllable clock; build 17 installed in `/Applications` with matching executable (the running session was not relaunched) | Offline, manual (Mac) install | Real mic and provider timing; cross-app shortcut |
| [personality-settings-refresh](../history/build-notes/personality-settings-refresh.md) | Build 18: personality and answer-length cards | 1,362 tests; panel bindings and previews | Offline, native render | Relaunch; physical keyboard and click; full VoiceOver |
| [sidebar-background-button-removal](../history/build-notes/sidebar-background-button-removal.md) | Build 19: sidebar icon removed | 1,362 tests; dark sidebar fixture inspected | Offline, native render | Physical use of the installed app |
| [companion-first-launch](../history/build-notes/companion-first-launch.md) | Build 20: companion-first launch, no Dock icon | 1,364 tests; installed app relaunched and showed only the companion window | Offline, manual (Mac) | Visual Dock check; launch on macOS 14 |
| [tavi-live-voice](../history/build-notes/tavi-live-voice.md) | Build 21: Tavi voice on Gemini 3.8 Live | 1,367 tests; synthetic-text session: setup accepted, one mock tool call, audio returned; build 21 installed, quit and relaunched, showing only the companion | Offline, provider run, manual (Mac) install | Mic permission, keyboard capture in other apps, audible playback, long sessions |
| [ptt-activity-boundaries](../history/build-notes/ptt-activity-boundaries.md) | Build 22: explicit PTT activity markers | 1,373 tests; synthetic 16 kHz audio produced a transcript and Tavi audio in 7.6 s | Offline, provider run | Physical mic and keyboard; audio routing; playback quality |
| [script-approval-purpose](../history/build-notes/script-approval-purpose.md) | Build 23: script purpose shown on the companion | 1,376 tests; preview; installed build 23 relaunched to the companion alone | Offline, native render, manual (Mac) | A real model-generated approval during a mic session |
| [companion-top-edge](../history/build-notes/companion-top-edge.md) | Build 24: companion reaches the top edge | 1,378 tests; AppKit frame-constraint regression; installed build 24 | Offline, native render | Real dragging; the relaunch waited on a Keychain prompt (see remaining.md for the later result) |
| [model-readiness-foundation](../history/build-notes/model-readiness-foundation.md) | Source after build 24 (2026-10-09): model boundary, eight offline evaluations | 1,387 tests in 42.2 s; 107/107 changed lines covered; evaluations 8/8 | Offline | Live-provider comparison; own-model adapter; any installed-app or hardware check |
| [remaining](../history/remaining.md) ("Before broader distribution", "Planned computer-control feature") | 2026-12-19: stable local signing, second Mac, computer-control wiring | Re-signed relaunch raised no Keychain prompt; the development-signed build-24 DMG (`dist/release-v1.1.0/Ivy-1.1.0.dmg`) launches on another Apple silicon Mac; computer control wired with offline tests | Keychain relaunch: lead-checked after the owner answered the Keychain prompts. Second Mac: owner-reported. Computer control: offline | Real dragging and mic/speech grants after a rebuild; other macOS 14+ versions; all real-app computer control |
| — | `main` with the on-device model and the test-hang fix (2026-12-21) | `swift test`: "1528 tests in 211 suites" (core) passed 15 runs in a row (before the fix, runs hung or failed under load), and "149 tests in 22 suites" (UI); strict build with no warnings | Offline | Every hardware check; real voices for Voice ID; real-app computer control; on-device answer quality against Gemini |
| — | `main` after the dead-code cleanup (2026-12-21) | `swift test`: "1518 tests in 210 suites" (core) and "149 tests in 22 suites" (UI), each passed twice; strict build with no warnings. Nine core tests and one UI test went with the code they covered | Offline | Every hardware check; real voices for Voice ID; real-app computer control |
| — | `main` at `1476b4d` plus two test-timing fixes (2026-12-21): control_app, Skills by voice, demo mode, first green CI | `swift test`: "1527 tests in 210 suites" (core), passed 3 runs in a row, and "150 tests in 22 suites" (UI), passed 3 runs in a row; strict build with no warnings; CI green on `8e6146f` | Offline, CI | Every hardware check; real voices for Voice ID; real-app computer control |
| — | `main` at `789ded7`–`85231da` (2026-12-21): UI v2, approvals, Voice ID, Skills | `swift test`: "1512 tests in 206 suites" (core) and "149 tests in 22 suites" (UI), no failures; strict build with no warnings; changed lines ≥ 80% covered per change | Offline | Every hardware check; real voices for Voice ID; real-app computer control |
| [performance-audit](performance-audit.md) | UI v2 (`dc9bd06`) and earlier, 2026-12: launch, idle CPU, memory, leaks, push-to-talk latency | Launch median 272 ms (6 runs); idle CPU 0.25–0.33% in two short clean windows after the redraw fix (was ≈3.5%); leaks only inside Apple audio | Manual (Mac), `ps`, `footprint`, Instruments, DEBUG timing log | The one-hour idle memory run; UI v2 leaks after a long session; other Macs |
| [hardware-checklist](hardware-checklist.md) | Build 24, development-signed (`dist/release-v1.1.0/Ivy-1.1.0.dmg`, 2026-12-19; `dist/Ivy-1.1.0.dmg` is the older ad-hoc build 24) | Nothing yet: 13 checks, all "not run" | Manual (to do) | Every row; computer-control real-app steps; the real-inbox email check; v1.0 → v1.1 upgrade and rollback |

## Other files in `docs/history/build-notes/`

These are plans and backlogs, not verification notes:

- [plan.md](../history/plan.md): implementation plan with dated build summaries.
- [todo.md](../history/todo.md): phase task list with completion ticks.
- [remaining.md](../history/remaining.md): open work and release blockers (also indexed above for its 2026-12-19 results).

Graduated trust, routines, memory and read-only email (built 2026-12-19 and 2026-12-20) have no dedicated
verification note either. Their offline evidence is `TrustTests.swift`, `RoutineTests.swift`, `MemoryTests.swift`
and `MailInboxTests.swift` in `Tests/IvyTests`; their threats are T11 to T14 in the [threat model](../06-threat-model.md).
None has been checked on hardware.

Computer control has no dedicated verification note. Its threats, mitigations and open gaps, each with code and test
citations, are in the [threat model](../06-threat-model.md). Its offline evidence is the `ComputerControl*`
test files in `Tests/IvyTests` and `Tests/IvyUITests`. The 30-task evaluation in
[Phase 19](../history/roadmap/phase-19-computer-control.md) runs against mocks.
