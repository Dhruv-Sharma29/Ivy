<p align="center">
  <img src="docs/assets/icon.png" width="128" height="128" alt="Ivy app icon: a pixel mascot face">
</p>

<h1 align="center">Ivy</h1>

<p align="center">
  A native macOS assistant written in Swift 6 and SwiftUI that talks, sees your screen and uses Mac tools,<br>
  and runs a risky action only after you click to approve it.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/UI-SwiftUI-0A84FF" alt="SwiftUI">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="License: MIT"></a>
  <a href="https://github.com/Dhruv-Sharma29/Ivy/actions/workflows/ci.yml"><img src="https://github.com/Dhruv-Sharma29/Ivy/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
</p>

<p align="center">
  <img src="docs/assets/screenshots/activity.png" width="100%" alt="Ivy's Activity window: a sidebar of conversations and tasks, and a conversation where Ivy confirms a focus hour on the calendar">
</p>
<p align="center"><sub>Activity, captured from the app in demo mode: invented conversations and a finished task, no
personal data (<code>scripts/run-ivy-demo.sh</code>). What each part does: <a href="docs/01-using.md#the-activity-window">Using Ivy</a>.</sub></p>

Status (2026-12-21): built and covered by offline tests; hardware acceptance has not started; the only published
release is v1.0.0. Tests: 1,528 core and 149 UI tests passed on 2026-12-21
([verification index](docs/verification/README.md)). Last green CI commit:
[8e6146f](https://github.com/Dhruv-Sharma29/Ivy/actions/runs/50758475085) (2026-12-21).

- **What it does:** one shortcut, ⌃⌥Space, does both: hold it to talk (push-to-talk), or tap it to open Summon
  and type. You can show it your screen, and let it use Mac tools such as Calendar, Reminders, Notes, Finder,
  Mail drafts, git and the shell.
- **Scope:** macOS 14 or later (the v1.0.0 release needs Apple silicon), running on Google's Gemini models, or for text, Apple's on-device model (macOS 26 or later). Most features exist only in
  source; the published v1.0.0 has voice, push-to-talk and approval cards.
- **Proof:** offline tests with fakes for the network, microphone, Keychain and other apps; a
  [threat model](docs/06-threat-model.md) where every claim cites code or a test; a
  [hardware checklist](docs/verification/hardware-checklist.md) whose 13 checks are all "not run".

**Built with:** Swift 6 (strict concurrency), SwiftUI and AppKit, Core ML, the Gemini REST and Live APIs. No
third-party Swift packages.

## How it works

```mermaid
flowchart LR
    U["You: voice, Summon or chat"] --> M["Gemini model"]
    M -->|"proposes a tool call"| V["Argument validation"]
    V --> G["SafetyGate"]
    G -->|"safe: reads, opening apps"| R["Tool runs"]
    G -->|"risky"| C["Approval card"]
    C -->|"you click Do it"| R
    G -->|"granted category"| R
    R -->|"result"| M
```

Ivy lives as a small on-screen companion and a menu-bar icon, and opens a full workspace when you need it. Ivy
is built around approvals: the model can propose an action, and a risky one runs only after you click to approve
it. The full path, with code citations, is in the
[threat model's enforcement path](docs/06-threat-model.md#enforcement-path); the build spec is the
[architecture doc](docs/04-architecture.md).

## Results

| What | Number | Source |
|---|---|---|
| Offline tests (2026-12-21) | 1,528 core tests in 211 suites, 149 UI tests in 22 suites, no failures | [Verification index](docs/verification/README.md) |
| Changed-line coverage rule | At least 80% of changed lines covered | [CONSTRAINTS.md](CONSTRAINTS.md) |
| Launch to first frame | Median 272 ms over 6 runs, release build, one M4 Mac | [Performance audit](docs/verification/performance-audit.md) |
| Idle CPU after the redraw fix | 0.25–0.33% in two short clean windows (target 0.5%; ≈3.5% before) | [Performance audit](docs/verification/performance-audit.md) |
| Hardware checks run | 0 of 13 | [Hardware checklist](docs/verification/hardware-checklist.md) |

## What it can do

Status on 2026-12-21. "Offline" means `swift test` with fakes for the network, microphone, Keychain and other
apps. None of it has been through the hardware checklist yet. Per-feature detail is in the
[capability map](docs/05-capabilities.md).

| Capability | Status | Checked by |
|---|---|---|
| Chat and live voice (push-to-talk, interruption, optional "Hey Ivy") | Built | Offline; one run against Gemini Live using synthetic audio. Real microphone and AirPods not checked |
| Voice ID ("Hey Ivy" wakes Ivy only for your voice) | Built | Offline; the bundled speaker model checked with macOS voices standing in for people. Real voices not checked |
| Screen understanding and the annotation arrow (`point_at`) | Built | Offline and render tests. Real capture permission and pointing not checked |
| Mac tools: calendar, reminders, notes, files, mail drafts, git, shell and more | Built | Offline. Most tools have never run on a real Mac |
| Multi-step tasks with per-step approval | Built | Offline |
| Skills (`/name` with an optional tool list, shared as files) | Built | Offline and render tests |
| Computer control (`/desktop`, or ask in chat or by voice) | Wired into the app | Offline safety tests only. Not yet accepted on real apps |
| Routines: the Morning briefing | Built | Offline. A week of unattended runs not observed |
| Memory of approved facts | Built | Offline and render tests |
| Read-only email from Apple Mail | Built | Offline with synthetic mail. Not run against a real inbox |
| On-screen companion with compact approvals | Built | Offline and render tests. Real dragging not checked |
| Model choice: Gemini, or Apple's on-device model for text | Built | Offline, plus one live run of the on-device model on one M4 Mac (a reply and a proposed tool call). Quality not compared with Gemini |
| Floating task panel, generated-file gallery, usage dashboard, own-model adapter | Not built | n/a |

## Screenshots

All captured from the app in demo mode with invented data, except the approval card, which the UI tests render
offline from fixture data. What each screen does: [Using Ivy](docs/01-using.md).

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/assets/screenshots/task.png" alt="A finished task in Activity: the result, then a timeline of three completed steps"><br><sub><a href="docs/01-using.md#tasks">A finished task: the result, then each step</a></sub></td>
    <td align="center" width="50%"><img src="docs/assets/screenshots/companion-approval.png" width="240" alt="Ivy's pixel companion with an approval card for an AppleScript that opens YouTube in Safari, with Cancel and Do it buttons"><br><sub><a href="docs/01-using.md#approval-cards">The companion asking before it runs a script</a></sub></td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/assets/screenshots/trust-memory.png" alt="Trust window, What Ivy remembers: three facts grouped as a project, a goal and a preference, each with Edit and Delete"><br><sub><a href="docs/01-using.md#settings-and-trust">Trust › What Ivy remembers</a></sub></td>
    <td align="center" width="50%"><img src="docs/assets/screenshots/settings.png" alt="Ivy Settings: five personality cards including Concierge, answer length, and Show Ivy on screen"><br><sub><a href="docs/01-using.md#settings-and-trust">Settings with the five tones</a></sub></td>
  </tr>
</table>

## Quick start

You need Xcode with a Swift 6 toolchain (last checked with Swift 6.4.2 on 2026-12-20). The package targets
macOS 14 and has no third-party dependencies.

```bash
./scripts/run-ivy-app.sh                            # build, sign and launch .build/Ivy.app
./scripts/run-ivy-demo.sh                           # demo mode: invented data, own settings, no API key
swift test                                          # run the test suite
swift build -Xswiftc -strict-concurrency=complete   # strict build, must have zero warnings
swift build -c release -Xswiftc -strict-concurrency=complete
git diff --check
```

UI tests render previews into `/private/tmp/ivy-ui-review`. They don't show behavior on a real microphone,
AirPods or another Mac.

`run-ivy-app.sh` replaces any running Ivy, so finish active work first. It signs with a local development
identity when the Mac has one, and ad hoc otherwise. Logs go to `~/Library/Logs/Ivy.log`. Use this signed app
for microphone, speech and permission testing; `swift run Ivy` works for development but turns off speech
interruption, idle "Hey Ivy" and notifications. Save the key in Settings, or export `GEMINI_API_KEY` in the
launching shell. Never put real keys in source or tracked files. Packaging and notarization are in
[docs/09-release.md](docs/09-release.md).

### Install the published release

1. Download `Ivy-1.0.0.dmg` from the release, open it and drag Ivy to Applications.
2. Open Ivy. macOS blocks it because it is not notarized. Click **Done**, open **System Settings › Privacy &
   Security**, choose **Open Anyway** for Ivy, authenticate and confirm **Open**.
3. Save a Gemini API key in Ivy's settings. The key is stored in the macOS Keychain.

Troubleshooting, updating and rollback are in [docs/02-install.md](docs/02-install.md).

## What changed since v1.0.0

The only published release is
[v1.0.0](https://github.com/Dhruv-Sharma29/Ivy/releases/tag/v1.0.0) (2026-09-29): `Ivy-1.0.0.dmg`,
2,002,370 bytes, SHA-256 `41772e334e1f9405edc8569b91ed209fc4028d643accdb659567d06b6456ee57` as GitHub records
it. It needs macOS 14 or later on Apple silicon and is not notarized. Most features above came after v1.0.0
and exist only in source; no v1.1.0 release is published.

v1.0.0 has voice, push-to-talk and approval cards only. The companion, workspace, tasks, graduated trust,
routines, memory, email and computer control need a source build (above). The build-by-build history is in
[CHANGELOG.md](CHANGELOG.md).

## Safety model

### Approval cards

Some tools run without asking: reads (files in your home folder, git status, search) and low-impact actions
(volume, media playback, notifications, opening apps). Everything else, including tools added later, stops at a
card that names the action and its details. Nothing runs until you click **Do it** (or press ⌘Return), unless
you earlier granted that kind of action (below). Text the model writes, a typed "yes", a plan, a link or a
schedule can't approve a card.

- The full card or sheet in the workspace shows scripts, shell commands and deletes whole. A file write shows
  the first 300 characters and the total length, and a desktop typing card shows a 40-character preview. See
  T1 in the [threat model](docs/06-threat-model.md).
- The compact card on the companion approves only what it shows in full: a detail of at most 160 characters
  and 4 lines that fits the card. Anything longer, and every memory write or email read, offers **Review…**
  instead, which opens the full card.
- Voice never approves by speech. While a card is open, your speech is not sent to the model. Voice can stop
  or cancel, and approval takes a click or ⌘Return. Voice sessions get no session or always-allow grants, so
  every risky voice action asks.

### Graduated trust

Each category of action has one of three levels: always ask, allowed for this session (until Ivy quits, at most
8 hours), or always allowed. Only a short allowlist can be raised: adding calendar events, creating or
completing reminders, creating notes, opening email drafts, moving and tiling windows, turning Wi-Fi on, and
staging or unstaging files in git. A grant is created only when you click its button on a card, with one
exception: everything on that list starts as always allowed, and Trust lists each with Revoke. Opening a web page never asks, like opening an app. The model can't create a grant, and Settings can only
list and revoke them. Voice uses the same grants as chat.

### Locked to always ask

Everything not on that allowlist, including tools added later. That covers every delete and file write;
anything that sends or publishes in your name (`git push`, GitHub posts; email is only ever drafted); every
shell command, AppleScript and project command; git actions that can run repository hooks; writing the
clipboard; turning Wi-Fi off; and control of a new app. Since 2026-12-21 private reads (screen, clipboard,
notes, contacts, the Mail inbox), memory and follow-ups are allowed by default too, and a link opened within two
minutes of a private read asks first. Ivy has no payment tool.
Paying for something could only happen through a tool that always asks: desktop control, the shell or
AppleScript.

### Prompt injection

Ivy treats text from web pages, the screen and email as untrusted data.

- In computer control, screen text goes to the model as data. Every action is pinned to the one app you
  approved. Routine clicks, scrolling and one-line typing there run without a card; dragging, shortcuts,
  Return or Delete, multi-line text and buttons like Delete, Send or Pay still ask. Trust › Done without
  asking lists everything that ran without a card. See T16 in the [threat model](docs/06-threat-model.md).
- In chat, email is read by a separate model request that has no tools. Chat receives only that reader's
  cleaned answer, and any tool call in the rest of that turn is refused. Voice can read email too; afterwards
  every risky voice action still asks.
- The Morning briefing routine writes its summary with one model call that has no tools. Anything risky a
  routine reaches waits for you to review.

Model output can never approve a card. A granted category runs without one, so injected text could trigger it,
which is why only visible, undoable actions can be granted. Details, code citations and open gaps are in the
[threat model](docs/06-threat-model.md). Quality and safety rules for contributors are in
[CONSTRAINTS.md](CONSTRAINTS.md).

## Limitations

- Hardware acceptance has not started. The [hardware checklist](docs/verification/hardware-checklist.md) has 13
  numbered checks, and all 13 are "not run". Its computer-control and real-inbox email steps are not run either.
  Evidence per build is in the [verification index](docs/verification/README.md).
- Computer control is wired into the app but not yet accepted on real apps.
- v1.0.0 is not notarized, and Ivy has no App Sandbox; the model provider sees window contents.
- Prompt injection is unsolved in general, and Voice ID filters false wakes but is not authentication. See the
  threat model's [known limits](docs/06-threat-model.md#known-limits).
- The performance numbers come from one Mac; the one-hour idle memory run has not been done.

## Privacy and permissions

Ivy asks for each macOS permission when a feature first needs it. A macOS grant is separate
from Ivy's own approval card: granting Calendar access does not approve any calendar change.

| Permission | Used for |
|---|---|
| Microphone, Speech Recognition | Live voice, push-to-talk, "Hey Ivy" |
| Screen Recording | Screen and window capture |
| Calendars, Reminders, Contacts | The matching tools |
| Automation | AppleScript, Notes, media control, Finder selection and reading the Mail inbox |
| Accessibility | Moving windows, computer control |
| Notifications | Reminders, follow-ups and the Morning briefing |

With **On this Mac** chosen in Settings, text requests stay on the Mac; voice still goes to Gemini Live.
Keys live in the Keychain. Saved history keeps text and short redacted tool notes, never images, audio or raw
tool output. See [permissions and entitlements](docs/07-permissions-and-sandbox.md) and
[persistence and security](docs/08-persistence-and-security.md).

## Where to go next

Start with [Using Ivy](docs/01-using.md): approvals, tool cards, voice recovery, the annotation arrow, tasks.
Every other doc, with who it is for and a reading order, is in the [docs index](docs/README.md).

## Third-party material, author and license

[NOTICE](NOTICE): third-party material. Voice ID uses a Core ML conversion of the WeSpeaker ResNet34 speaker
model (pyannote community-1, converted by Fluid Inference), CC-BY-4.0. Ivy uses no datasets.

Author: Dhruv Sharma. License: [MIT](LICENSE).
