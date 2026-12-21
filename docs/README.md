# Ivy docs

This index lists every doc, what it covers and who it is for. Start with the project [README](../README.md) for
the overview.

| # | Doc | Covers | For |
|---|---|---|---|
| 01 | [Using Ivy](01-using.md) | Every user-facing feature: the companion, Activity, chat, approval cards, voice, tasks, computer control, routines, memory, email, settings | Users, reviewers |
| 02 | [Installing](02-install.md) | Which build to use, Gatekeeper, troubleshooting, updating | Users |
| 03 | [Keyboard map](03-keyboard.md) | The two global keys and the shortcuts in each window | Users |
| 04 | [Architecture](04-architecture.md) | The behaviour and architecture spec Ivy was built from | Contributors, reviewers |
| 05 | [Capability map](05-capabilities.md) | What exists in source, where it lives and how it was checked | Reviewers, contributors |
| 06 | [Threat model](06-threat-model.md) | How Ivy decides whether a proposed action runs; T1–T16 with code citations; known limits | Reviewers, security readers |
| 07 | [Permissions and sandbox](07-permissions-and-sandbox.md) | macOS permissions, entitlements and the hardened runtime | Contributors, security readers |
| 08 | [Persistence and security](08-persistence-and-security.md) | Where data is stored, with file permissions and boundaries | Contributors, security readers |
| 09 | [Release guide](09-release.md) | Building, signing, notarizing and distributing a release | Maintainers |
| 10 | [UI design](10-ui-design.md) | The UI v2 spec: five surfaces, tokens, approvals | Designers, contributors |

## Reading order

For a quick review: [README](../README.md) → [Using Ivy](01-using.md) → [Threat model](06-threat-model.md) →
[Capability map](05-capabilities.md). To work on the code: [Architecture](04-architecture.md) →
[CONSTRAINTS.md](../CONSTRAINTS.md) → [Persistence and security](08-persistence-and-security.md) →
[Permissions and sandbox](07-permissions-and-sandbox.md).

## Evidence and history

- [Verification index](verification/README.md): what was checked for each build, and how.
- [Hardware checklist](verification/hardware-checklist.md): physical checks offline tests can't cover.
- [Performance audit](verification/performance-audit.md): launch, idle CPU, memory, leaks and voice latency.
- [Roadmap status](history/roadmap/README.md), [remaining work](history/remaining.md), the original
  [plan](history/plan.md) and [task list](history/todo.md).
- [Build notes](history/build-notes/): one dated note per build.
- [Assets](assets/): the screenshots used in the README, and design notes for the icon and the companion.
- [CHANGELOG.md](../CHANGELOG.md): build-by-build history. [NOTICE](../NOTICE): third-party material.
