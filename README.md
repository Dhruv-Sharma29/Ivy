# Ivy

Ivy is a native macOS assistant written in Swift 6 and SwiftUI. One shortcut, ⌃⌥Space, does both: hold it to talk
(push-to-talk), or tap it to open Summon and type. You can show it your screen, and let it use Mac tools such as Calendar, Reminders, Notes, Finder, Mail drafts, git and
the shell. It runs on Google's Gemini models. Ivy is built around approvals: the model can propose an action,
and a risky one runs only after you click to approve it. Ivy lives as a small on-screen companion and a
menu-bar icon, and opens a full workspace when you need it.

<!-- Demo GIF goes here once the new UI exists. -->

## Safety model

### Approval cards

Some tools run without asking: reads (files in your home folder, git status, search) and low-impact actions
(volume, media playback, notifications, opening apps). Everything else, including tools added later, stops at a
card that names the action and its details. Nothing runs until you click **Do it** (or press ⌘Return), unless
you earlier granted that kind of action (below). Text the model writes, a typed "yes", a plan, a link or a
schedule can't approve a card.

- The full card or sheet in the workspace shows scripts, shell commands and deletes whole. A file write shows
  the first 300 characters and the total length, and a desktop typing card shows a 40-character preview. See
  T1 in the [threat model](docs/THREAT-MODEL.md).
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
staging or unstaging files in git. A grant is created only when you click its button on a card. The model
can't create one, and Settings can only list and revoke them.

### Locked to always ask

Everything not on that allowlist, including tools added later. That covers every delete and file write;
anything that sends or publishes in your name (`git push`, GitHub posts; email is only ever drafted); every
shell command, AppleScript and project command; git actions that can run repository hooks; all desktop
control; private reads that go to the model (notes, contacts, clipboard, screenshots, email; file reads are
the exception and run without a card); memory writes; and scheduled follow-ups. Ivy has no payment tool.
Paying for something could only happen through a tool that always asks: desktop control, the shell or
AppleScript.

### Prompt injection

Ivy treats text from web pages, the screen and email as untrusted data.

- In computer control, screen text goes to the model as data. Every action is pinned to the one app you
  approved. Routine clicks, scrolling and one-line typing there run without a card; dragging, shortcuts,
  Return or Delete, multi-line text and buttons like Delete, Send or Pay still ask. Trust › Done without
  asking lists everything that ran without a card. See T16 in the [threat model](docs/THREAT-MODEL.md).
- In chat, email is read by a separate model request that has no tools. Chat receives only that reader's
  cleaned answer, and any tool call in the rest of that turn is refused. Voice can read email too; afterwards
  every risky voice action still asks.
- The Morning briefing routine writes its summary with one model call that has no tools. Anything risky a
  routine reaches waits for you to review.

Model output can never approve a card. A granted category runs without one, so injected text could trigger it,
which is why only visible, undoable actions can be granted. Details, code citations and open gaps are in the
[threat model](docs/THREAT-MODEL.md). Quality and safety rules for contributors are in
[CONSTRAINTS.md](CONSTRAINTS.md).

## What it can do

Status on 2026-12-20. "Offline" means `swift test` with fakes for the network, microphone, Keychain and other
apps. None of it has been through the hardware checklist yet. Per-feature detail is in the
[capability map](CAPABILITY-MAP.md).

| Capability | Status | Checked by |
|---|---|---|
| Chat and live voice (push-to-talk, interruption, optional "Hey Ivy") | Built | Offline; one run against Gemini Live using synthetic audio. Real microphone and AirPods not checked |
| Screen understanding and the annotation arrow (`point_at`) | Built | Offline and render tests. Real capture permission and pointing not checked |
| Mac tools: calendar, reminders, notes, files, mail drafts, git, shell and more | Built | Offline. Most tools have never run on a real Mac |
| Multi-step tasks with per-step approval | Built | Offline |
| Computer control (`/desktop`) | Wired into the app | Offline safety tests only. Not yet accepted on real apps; voice can't start it |
| Routines: the Morning briefing | Built | Offline. A week of unattended runs not observed |
| Memory of approved facts | Built | Offline and render tests |
| Read-only email from Apple Mail | Built | Offline with synthetic mail. Not run against a real inbox |
| On-screen companion with compact approvals | Built | Offline and render tests. Real dragging not checked |
| Floating task panel, generated-file gallery, usage dashboard, own-model adapter | Not built | n/a |

## Current release

The only published release is
[v1.0.0](https://github.com/Dhruv-Sharma29/Ivy/releases/tag/v1.0.0) (2026-09-29): `Ivy-1.0.0.dmg`,
2,002,370 bytes, SHA-256 `41772e334e1f9405edc8569b91ed209fc4028d643accdb659567d06b6456ee57` as GitHub records
it. It needs macOS 14 or later on Apple silicon and is not notarized. Most features above came after v1.0.0
and exist only in source; no v1.1.0 release is published.

## Install

1. Download `Ivy-1.0.0.dmg` from the release, open it and drag Ivy to Applications.
2. Open Ivy. macOS blocks it because it is not notarized. Click **Done**, open **System Settings › Privacy &
   Security**, choose **Open Anyway** for Ivy, authenticate and confirm **Open**.
3. Save a Gemini API key in Ivy's settings. The key is stored in the macOS Keychain.

v1.0.0 has voice, push-to-talk and approval cards only. The companion, workspace, tasks, graduated trust,
routines, memory, email and computer control need a source build (below).

Troubleshooting, updating and rollback are in [docs/INSTALL.md](docs/INSTALL.md).

## Verification

On 2026-12-20, `swift build --build-tests` followed by `swift test --skip-build` passed with no failures. The
test runner printed "1536 tests in 208 suites" for the core target and "71 tests in 12 suites" for the UI
target. These are offline tests. [CONSTRAINTS.md](CONSTRAINTS.md) requires changed lines to be at least 80%
covered by tests and the strict-concurrency build to have no warnings.

Hardware acceptance has not started. The [hardware checklist](docs/verification/hardware-checklist.md) has 13
numbered checks, and all 13 are "not run". Its computer-control and real-inbox email steps are not run either.
Evidence per build is in the [verification index](docs/verification/README.md).

## Build from source

You need Xcode with a Swift 6 toolchain (last checked with Swift 6.4.2 on 2026-12-20). The package targets
macOS 14 and has no third-party dependencies.

```bash
./scripts/run-ivy-app.sh                            # build, sign and launch .build/Ivy.app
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
interruption, idle "Hey Ivy" and notifications. Save the key in Settings, or export `GEMINI_API_KEY` in the launching
shell. Never put real keys in source or tracked files. Packaging and notarization are in
[docs/RELEASE.md](docs/RELEASE.md).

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

Keys live in the Keychain. Saved history keeps text and short redacted tool notes, never images, audio or raw
tool output. See [permissions and entitlements](docs/PERMISSIONS_AND_SANDBOX.md) and
[persistence and security](docs/PERSISTENCE_AND_SECURITY.md).

## Docs

- [Using Ivy](docs/USING.md): approvals, tool cards, voice recovery, the annotation arrow, tasks
- [Installing](docs/INSTALL.md): Gatekeeper, troubleshooting, updating
- [Keyboard map](docs/KEYBOARD.md): the two global keys (⌃⌥Space to summon or talk, ⌃⌥⌘. to stop desktop control)
- [Capability map](CAPABILITY-MAP.md): what exists in source and how it was checked
- [Threat model](docs/THREAT-MODEL.md)
- [Verification index](docs/verification/README.md) and [hardware checklist](docs/verification/hardware-checklist.md)
- [Roadmap status](docs/roadmap/README.md) and [remaining work](tasks/remaining.md)
- [SPEC.md](SPEC.md): behavior and architecture
- [CONSTRAINTS.md](CONSTRAINTS.md): quality and safety rules
- [Release guide](docs/RELEASE.md): signing, packaging, notarization
- [CHANGELOG.md](CHANGELOG.md): build-by-build history
- [NOTICE](NOTICE): third-party material. Voice ID uses a Core ML conversion of the WeSpeaker ResNet34
  speaker model (pyannote community-1, converted by Fluid Inference), CC-BY-4.0
