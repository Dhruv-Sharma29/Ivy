# Ivy UI v2

This spec covers the rebuild of Ivy's interface layer (`Sources/Ivy`), which happens on the `ui-v2` branch.
`IvyCore` behaviour does not change. Only the settings model changes, and old settings files still load.

## Thesis

Ivy is an assistant that lives beside your work and never acts behind your back. The UI has two jobs.
Starting a request must take one key, and anything that needs your approval must be impossible to miss.
Everything else stays out of the way.

Ivy is remembered by two things: the pixel-art companion (Ivy's mascot) and the ivy-leaf cursor it uses
when it controls an app. Both carry the identity, so the rest of the interface stays quiet and native.

## Five surfaces

| # | Surface | Replaces | Job |
|---|---|---|---|
| 1 | **Presence** | Companion (restyled, same character) | Shows Ivy's state at a glance (idle, listening, thinking, speaking, acting, needs approval), with live captions and compact approvals beside it |
| 2 | **Summon** | Command bar, Home "start something", quick-chat bar, menu-bar popover | One shortcut: hold ⌃⌥Space to talk, or tap it to type. You can attach the screen from here |
| 3 | **Activity** | Home, Chat, Library, Tasks, sidebar | One window. The current task and any pending approval head the timeline, with past conversations and tasks below; an approval opens as the window's native sheet |
| 4 | **Trust** | Permissions, Privacy & Data, Personalization › Memory, Settings › Trust grants | What Ivy may do without asking, what it remembers, macOS permission status, and your data |
| 5 | **Settings** | Nine panes | One short page with about 11 items |

Two overlays stay: the screen annotation arrow, and the computer-control panel. During desktop control the panel
always shows Stop, and the leaf cursor marks the target.

The menu bar icon opens a plain menu with these items: Summon, Open Activity (⌘O), Trust…, Settings… (⌘,), and Quit Ivy (⌘Q).
There is no popover. The dead `IvyPopoverView` (722 lines, never constructed) is deleted.

## Approvals (release blocker)

- A pending approval cannot be missed. All three surfaces show it at once:
  - Presence turns amber and shows the compact card.
  - Activity shows it as its native approval sheet (modal, full request, ⌘Return scoped to the sheet), and "Now" in the timeline says an approval is waiting.
  - The Activity window comes forward when the approval was not started from another app, and always when "Show
    Ivy on screen" is off. A plan waiting for its OK follows the same rule.
- An approval is never auto-dismissed. It ends only on a click (or ⌘Return), Cancel, Stop, or the existing
  stale-card rules in `IvyCore`.
- The compact card keeps its current rule: it approves only a detail it shows in full, and anything else
  offers **Review…** (`ConfirmationCardView.canApprove`).
- Speech never approves. A session grant ("Allow for this session") may come from the compact card's "…" menu, which
  appears only beside "Do it", when the card shows the whole detail. "Always allow" appears only on the full card
  and the sheet, and keeps its second confirmation.
- Every existing approval test keeps passing unchanged.

## Tokens

**Colour.** Ivy green is the identity, and indigo becomes the secondary accent. All contrast figures are measured
against Ivy's canvas.

| Token | Light | Dark | Use | Contrast |
|---|---|---|---|---|
| `ivy` | (0.12, 0.40, 0.20) | (0.40, 0.74, 0.46) | Primary actions, selection, focus, links | 6.6:1 on light canvas; 7.3:1 on dark canvas; white text on light `ivy` 7.0:1; dark-canvas text on dark `ivy` 7.3:1 |
| `sprout` | (0.90, 0.95, 0.91) | (0.16, 0.25, 0.19) | Selected-row and badge fill | `ivy` text on `sprout`: 6.1:1 light, 4.9:1 dark |
| `indigo` | today's `leaf` | today's `leaf` | Secondary accent (links in chat, info badges) | unchanged |
| `attention` | (0.63, 0.355, 0.00) | (0.98, 0.72, 0.30) | Pending approval, risk, warnings (amber) | at least 4.5:1 on canvas, surface and `sprout`; verified in tests |
| `danger` | (0.72, 0.11, 0.11) | (1.0, 0.50, 0.47) | Error text and symbols | at least 4.5:1 on canvas and surface; verified in tests |
| `dangerRed` | system red | system red | Destructive buttons only | system |
| `canvas`, `surface`, `sidebar` | unchanged | unchanged | Window backgrounds | unchanged |

- Use semantic system colours (`.primary`, `.secondary`, `Divider()`) everywhere else.
- Use one colour for one meaning. Green means "go / Ivy", amber means "needs you", red means "destructive" or an
  error. Good states are `.primary` text with a green symbol.
- Increase Contrast keeps the existing adaptive handling in `IvyTheme.adaptive`.

**Type.** Use system San Francisco only. Four sizes:
- 20 semibold for window and section titles;
- 13 regular for body, the macOS default;
- 15 semibold for Ivy's own voice (empty states, onboarding, captions);
- 11 medium for labels.

Monospaced (12) is for code and commands only. Never go below 11.

**Spacing.** Use only 4, 8, 12, 16, 20, 24 and 32. Outer padding is 20 and the gap between sections is 24.

**Shape.** Cards use a 12 pt radius and bubbles 16. Controls keep their system shapes.

**Motion.** Only these move:
- the companion's state changes;
- the leaf cursor;
- the approval arrival (one short ease-in, under 0.3 s).

Reduce Motion turns all three into instant changes. Nothing animates while idle except the companion's idle
gestures, and those must cost under 0.5 % CPU (measured: today they cost about 3.5 %).

## Surface details

### 1. Presence

The companion character, its sprite sheets and its moods stay exactly as they are.

- The status pill, caption bubble and compact approval card take the new tokens.
- The pill and the card's edge turn `attention` amber while an approval waits.
- Captions show above the character and no longer depend on the `showLiveTranscript` toggle.
- Dragging and placement work as today. `companionCorner` is removed, and the position is still saved silently.
- Hidden only when "Show Ivy on screen" is off. In that case approvals fall back to Activity, which comes forward.

### 2. Summon

- **⌃⌥Space** works two ways:
  - **Hold** is push-to-talk, exactly as today.
  - **Tap** (released within 0.35 s with no speech) opens the Summon panel instead of being dropped.
- The Summon panel is a floating panel centred in the upper third of the active screen, 560 pt wide. It holds:
  - one text field;
  - an "Attach screen" button (⌘⇧S inside the panel);
  - a mic button;
  - the last reply in a single line.
- Return sends. Esc closes. The panel follows `panels.md`: no minimize, and it hides when Ivy is inactive.
- The separate ⌃⌥⌘K (command bar) and ⌃⌥⌘S (screen help) global hotkeys are removed. Screen help is the
  panel's Attach button.
- ⌃⌥⌘. (stop desktop control) stays; it is registered only while a desktop session is running.

### 3. Activity

```
┌ Activity ─────────────────────────────────────────────────────────────┐
│ [search conversations and tasks]          │  conversation / task detail │
│ NOW                                       │  …                          │
│  ⚠ Approval waiting                       │  ┌ approval sheet ────────┐ │
│  ● Task: tidy Downloads (step 2/4)        │  │ Run Shell Command      │ │
│ TODAY                                     │  │ …full request…         │ │
│  ○ What needs my reply today?             │  │      [Cancel] [Do it]  │ │
│  ○ Morning briefing                       │  └────────────────────────┘ │
│ YESTERDAY                                 │  [ composer ]               │
└───────────────────────────────────────────────────────────────────────┘
```

- `NavigationSplitView`:
  - The sidebar is one searchable timeline. It starts with **Now** (the running task, the open conversation),
    followed by day groups. Conversations and tasks are mixed, each marked with a symbol.
  - The detail pane shows the selected conversation (messages, composer, attachments) or the selected task
    (plan, steps, report).
  - An approval opens as the window's native sheet (today's `ConfirmationSheetView`), whatever is selected. The sheet is kept because it is modal, shows the whole request and scopes ⌘Return; a pinned card would need new safety work to match it.
- Library features (pin, archive, export, search) move into the timeline's context menu and toolbar.
- Home's "start something" goes away. Summon and the composer cover it.
- Window: minimum 720×480, resizable, with full screen supported. Every command is also in the menu bar.

### 4. Trust

A window opened from the menu bar ("Trust…") with four sections in a sidebar:
1. **Allowed without asking:**
   - lists your session and standing grants, with Revoke;
   - lists what is always-ask, read-only, with the reason (from `TrustPolicy`).
2. **What Ivy remembers:** today's Memory section (`MemorySection`): facts with provenance, edit, delete,
   delete all, add, export.
3. **Mac permissions:** each permission's state with an "Open System Settings" button (from today's
   Permissions pane).
4. **Your data:**
   - save history on or off;
   - apps never shown to Ivy;
   - export diagnostics;
   - clear history.

   These come from today's Privacy & Data pane.

### 5. Settings

One page in the standard Settings window (⌘,), titled "Ivy Settings", with no toolbar panes. It has these groups.

| Group | Setting |
|---|---|
| Voice | Voice shortcut (⌃⌥Space / ⌃⌥⌘Space), "Hey Ivy" on/off |
| Ivy | Personality (sass), Answer length, Show Ivy on screen (Presence on/off) |
| Routines | Morning briefing on/off, time and steps (today's `RoutineSection`, collapsed), Quiet hours (on/off, start, end) |
| General | Open at login, Gemini API key |

"Save history" and "Apps never shown to Ivy" live in Trust › Your data, and Settings links to them.

**Fixed defaults (toggle removed, the field still decodes):**

| Field | Fixed value |
|---|---|
| `echoCancellation` | on (hands-free only; push-to-talk bypasses it) |
| `pauseWakeWordWhenLocked` | on |
| `autoTitleConversations` | on |
| `restoreLastConversation` | on |
| `showLiveTranscript` | on |
| `pushToTalkEnabled` | on |
| `saveVoiceTranscripts` | follows save history |
| `visionMaskSecrets` | always on |
| `visionTextOnly` / `visionKeepTextFromImages` | today's defaults |
| `companionShowWhileIdle` | on |
| `proactiveEnabled` / `proactiveReminders` / `proactiveCalendar` | folded into the Morning briefing routine |
| `headsUpMinutes` / `headsUpCalendars` | defaults |
| `loneIvyBargeIn` | default |
| `voicePatience` | normal |
| `voiceSpeakingPace` | normal |

**Removed:**
- `alwaysShowInDock`;
- `companionCorner`;
- ElevenLabs: Read Aloud, its key, `ttsSpeed`, `ttsStability`, `ttsStyle`, and the `ElevenLabs*` code in
  `IvyCore/Speech`, with its tests removed in the same commit and the reason given.

A real v1.1 settings fixture must load. Each removed toggle must land on the value in the fixed-defaults table,
and a test must check this.

## Accessibility (parity with today)

- Every control has a label.
- Keyboard-only use works: Tab order, ⌘O, ⌘,, ⌘N, ⌘F, Esc, ⌘Return on cards.
- The approval card is announced as modal.
- Reduce Motion, Increase Contrast, light and dark, and windows down to 720×480 are supported.
- Text never goes below 11 pt.

## Build order (each slice is a commit on `ui-v2`, with its own tests)

1. Delete the dead popover. Add the ivy-green tokens and apply them app-wide.
2. Settings model cut, migration fixture test, ElevenLabs removal, the one-page Settings.
3. The Trust window.
4. The Activity window, replacing Home, Chat, Library, Tasks and the sidebar.
5. Summon (tap and hold on ⌃⌥Space), replacing the command bar and the extra hotkeys.
6. Presence restyle, the approval states across surfaces, the idle-CPU fix for the companion.
7. Accessibility and review pass, docs, then merge to `main` once every surface works and the core suite is green.

Removed UI tests are removed in the commit that removes their surface, and the commit says why. Every new surface
gets layout tests, with snapshots in `/private/tmp/ivy-ui-review`.
