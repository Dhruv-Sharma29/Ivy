# Using Ivy

How Ivy behaves day to day. For what is built and how it was checked, see the
[capability map](05-capabilities.md). For shortcuts, see the [keyboard map](03-keyboard.md).

This describes the current source. The published v1.0.0 release has voice, push-to-talk and approval cards
only. The companion, Activity window, tasks, graduated trust, routines, memory, email and computer control need a
source build (see the [README](../README.md#quick-start)).

## Launch, companion and Activity

Opening Ivy starts only the on-screen companion and the menu-bar icon. Ivy has no Dock or Command-Tab entry
until you open a window: while Activity or Trust is open, Ivy shows a Dock icon and its own menus (File, Edit,
View, Conversation, Task and Workspace), and both go away when the last of those windows closes. Click the
companion or choose **Open Activity** (⌘O) from the menu bar to open the Activity window.

Choose **Work in Background** from the File menu or the menu-bar icon, or close Activity with its red
button, and Ivy keeps voice and approved tasks running with the companion visible. Work in Background also
keeps an unsent draft in the composer; closing the window drops it. Approvals then appear on
the companion, and suggestions don't reopen the window. **Quit Ivy** stops the app. Quit and relaunch after
installing an update, because closing the window only switches to background work.

## The Activity window

Activity is one window titled "Activity": a timeline on the left, and the selected conversation or task on the
right. It resizes down to 720×480 and supports full screen.

The timeline starts with **Now**: an **Approval waiting** row (amber) while something needs your answer, the
running task with its **Stop** button, and the open conversation. **Pinned** conversations come next, then
one group per day (Today, Yesterday, then dates) with conversations and finished tasks mixed. A speech bubble
marks a conversation, and a task shows its status symbol. Each row has a one-line subtitle: the last message,
or the task's status and step.

- Search (⌘F) covers conversations (titles and messages) and tasks (goal, report and status).
- The archive button in the toolbar, or View › Show Archived, shows archived conversations instead of the
  timeline.
- Right-click a conversation to Pin, Archive, Rename, Export (Markdown or JSON) or Delete. Delete asks first.
  The **Conversation** menu has the same actions for the selected conversation, plus Start Voice Session /
  End Voice Session, Attach… (an image or PDF) and Chat Instructions….
- The toolbar's folder menu (and the **Workspace** menu) picks the project Ivy's developer tools work in and
  starts the developer tasks.
- VoiceOver reads each row's kind first, for example "Conversation, pinned: Trip receipts, …".
- With nothing selected, Activity shows a welcome and the composer. The last conversation or task you selected
  comes back when you reopen Ivy.
- File › New Conversation (⌘N) and File › New Task, Task › Stop Task (⌘.) and Task › Review Approval… (⌘⇧Return)
  are in the menu bar; the Conversation menu acts on the selection. Reminders and the activity list stay in Trust › Your data.

While an approval is pending you can't open or start another conversation, or archive or delete the open
one, because that would cancel the approval.

### Presence

The companion is Ivy's presence on screen: the pixel character with a status pill under it ("Ivy · Ready",
Listening, Thinking, Speaking, Working, Needs approval). While Ivy speaks, the caption shows in a bubble above
the character. It can be dragged anywhere on screen, including up to the top edge, and stays where you drop it.

When nothing is happening the character holds still, blinks now and then, and every 48 seconds plays one short
idle gesture (a phone, a laptop, clasped hands) after a quiet 12 to 24 seconds. Between those moments it draws
nothing, so an idle Ivy costs almost no CPU. Real activity, dragging and Reduce Motion stop the gestures.

While an approval waits, the pill reads **Needs approval** in amber and the compact card below it has an amber
edge. Activity's timeline shows "Approval waiting" at the top of Now, and Summon's line shows the same amber
symbol. With **Show Ivy on screen** off (Settings › Ivy) the companion stays hidden and approvals go to
Activity, which comes forward. The companion's menu greys out End Voice Session and Stop Task when there is
nothing to end or stop.

## Chat

Return sends and Shift-Return adds a new line. Drafts are kept per conversation while the window is open.
The composer takes images and PDFs.

- `/agent <goal>` plans a multi-step task (see Tasks below).
- `/desktop [bundle id] <goal>` starts a computer-control task. Without a bundle ID it uses the frontmost
  other app, or Finder when there is none.
- Typed `/` skills you define in Settings › Ivy › More about you › Skills send their saved instructions. A skill
  can have a description and a list of the only tools it may use; that turn declares only those tools and refuses
  any other in code, and risky steps still ask. Export… writes a skill to a `.ivyskill` file. Import Skill… reads a
  file you pick and shows its instructions, tools and anything dropped before you choose Add Skill: someone else
  wrote it. Skills work in chat and Summon, and by voice ("Ivy, run my standup"): voice sees only skill names
  and descriptions until it uses one, and a skill's tool list holds for the rest of that voice turn.

Links of the form `ivy://new` and `ivy://conversation/<UUID>` open that conversation in Activity. A link never sends a message or runs a
tool. Active requests, approvals, tasks and voice sessions block switching conversations.

## Approval cards

Ivy asks only before actions that could do harm. Opening an app or a web page never asks, and everything that
reads or adds something you can see and undo starts as always allowed: calendar events, reminders, notes, mail
drafts, moving windows, Wi-Fi on, looking at your screen, reading the clipboard, notes, contacts or your Mail
inbox, remembering facts, follow-ups, and git stage/unstage. Each is listed in Trust › Done, and you can revoke any
of them in Trust › Allowed without asking. Scripts, shell commands, deletes, file writes, sending, git commits and
pushes, writing the clipboard, Wi-Fi off and controlling a new app always ask, and so does a link opened within two
minutes of a private read. There are two places to answer a card.

The full card is a sheet on the Activity window. It stays up whatever the timeline selects, and Activity
comes forward when it arrives, unless the request came from voice, or you are in another app and the window
is hidden: then the companion's card is the place to answer (with **Show Ivy on screen** off, or with VoiceOver
or Full Keyboard Access on, Activity always comes forward). A voice approval the companion's card can show in
full stays only on that card, even with Activity open, until you open Activity (Review…, the approval row or
the menu); one too long for the card shows as the sheet. Every new approval is announced to VoiceOver ("Ivy
needs your approval: …") wherever it appears. From the keyboard, **Review Approval…** in the menu bar (⌘⇧Return,
also on Summon's approval line) opens Activity on the approval; it never answers it. A task plan waiting for your OK follows the same rule. The sheet shows the action, an explanation and the details in a scrollable area, such
as a calendar event's title and time. Scripts, shell commands and deletes are shown whole. A file write shows
the first 300 characters and the total length, and a desktop typing card shows a 40-character preview (see T1
in the [threat model](06-threat-model.md)). **Cancel** and **Do it**
stay visible while you scroll. ⌘Return approves; plain Return never does. Escape cancels.

The compact card on the companion shows the action's reason and the detail it approves. It offers **Do it**
only when that detail is at most 160 characters and 4 lines and fits the card whole. Anything longer, and any
card marked for full review (memory writes, email reads), shows **Review…** instead, which opens the full card.
Both cards answer the same pending request. Hovering over, dragging, opening or hiding the companion never
approves anything.

For a few low-risk categories the full card also offers **Allow for this session** and **Always allow…**.
"Always allow" asks once more before it takes effect. The compact card offers only the session choice, from
its menu. A session grant ends when Ivy quits or after 8 hours. List and revoke grants in Trust ›
Allowed without asking. Calls run under a grant are marked in the activity feed.

## Tool cards

A tool card appears in the chat timeline when Ivy starts a tool, under the message that asked for it. Click
the disclosure arrow to expand it.

| Card detail | Meaning | Example |
|---|---|---|
| Tool name | The action being used | `file_op` |
| Arguments | Inputs supplied to the action | Read `notes.txt` |
| Status | Running, succeeded or failed | Succeeded |
| Output | The result or error | File contents, or "file not found" |

A running card may be waiting for your approval. Expanding a card never approves or reruns anything.
Credential fields are masked and long details are clipped with a notice. Detailed cards last for the
current session. Saved history keeps only a short, redacted note per tool call.

A diff's **Apply…** button drafts a `file_op` change into the composer for you to review. It does not write
anything on its own.

## Voice

Live voice uses Gemini Live with the Tavi voice. Push to talk is always on (pick the shortcut in Settings ›
Voice). Hold
⌃⌥Space (or ⌃⌥⌘Space if you picked it in Settings) from any app, speak and release. Releasing submits the
request and closes the push-to-talk microphone. You don't need to hold the keys while Ivy answers.

**Voice ID** (Settings › Voice › Recognize My Voice) makes "Hey Ivy" wake Ivy only for you. You say "Hey Ivy"
four times. Ivy turns each recording into a voice fingerprint with a speaker model that runs on this Mac (see
NOTICE), keeps only their average, and discards the audio. When "Hey Ivy" is heard, the last 2.5 seconds are
fingerprinted the same way. A voice that doesn't match is ignored, and Ivy goes back to listening. It filters a
TV or other people; it is not a lock. Push-to-talk and the keyboard work for anyone at your Mac, and a
recording of you could pass. The match threshold was set with macOS voices standing in for people and has not
yet been checked with real voices (see the hardware checklist). Forget My Voice deletes the fingerprint.

A tap is different from a hold. Released within 0.35 seconds with nothing said, the shortcut opens **Summon**
instead, and it sends no audio and no request to Gemini: the microphone audio of a tap is held back and
discarded (the voice connection opens and closes again without a turn). A quick press where you did speak is still
a request. A tap opens Summon even if voice couldn't start (for example, microphone access is off). During a
hands-free or "Hey Ivy" session, a tap opens Summon and leaves that session's turn alone.

### Summon

Tap ⌃⌥Space, or choose **Summon** in the menu bar, to type to Ivy from any app. The panel floats in the upper third
of the screen with the pointer and has one field (Return sends), **Attach screen** (⌘⇧S), a mic button that starts
a voice session, and one line underneath with Ivy's latest reply. Click the reply to open that conversation in
Activity. `/agent <goal>` plans a task and opens it in Activity; your `/` skills expand as in the composer. Esc,
clicking elsewhere or Ivy becoming inactive closes it, and your draft is kept for next time. Summon never shows an
approval: while one waits, its line reads **Approval waiting in Ivy** and opens Activity.

Ivy keeps listening for about 0.3 seconds after you release, so you don't have to wait for your last word
to finish before letting go. Anything you say while Ivy is still connecting is kept and sent first. Push to
talk uses your microphone without echo cancellation, which keeps quiet speech louder; hands-free sessions always
use it. With **Save conversations** on (Trust › Your data), what Ivy heard is saved in the chat too,
so you can see whether a word was misheard. Ivy is told to expect your Mac's language and accent, to follow
you when you mix languages (for example Hindi and English), and to ask when it isn't sure what you said.

Hold the shortcut again while Ivy is thinking or speaking to stop that reply and ask something else. While a
voice approval waits, the shortcut never answers or cancels it: a tap opens Summon, whose line says an approval is
waiting, and a hold does nothing. Speech never approves a card. While a card is open, voice can stop or cancel,
and approval needs a click.

Settings › Voice shows whether the shortcut registered. If another app holds it, quit that app or pick the
other shortcut.

"Hey Ivy" wake listening is a separate feature, off by default. It uses on-device speech recognition.

### Voice recovery

| Situation | What Ivy does |
|---|---|
| A tap (released within 0.35 seconds, nothing heard) | Sends no audio and no request, and opens Summon |
| A press shorter than half a second with nothing heard | Closes without submitting a voice turn. A longer press is submitted even if you spoke very quietly |
| Sound was captured, but no transcript, tool call or reply arrived | After 8 seconds, closes with "I couldn't confirm what you said. Please try again." |
| A recognized request or reply stops making progress | After 15 seconds without progress, closes with "Ivy's voice reply stalled. Please try again." |
| Reply content is still arriving | Renews the inactivity deadline |
| An approval is pending or a tool is still running | Leaves that review or execution outside the reply deadline |
| Generation finished and audio is still playing | Lets playback finish |

Ivy never repeats a failed command by itself, because the action may already have run before its spoken
confirmation stalled. These deadlines bound recovery. They don't promise an 8 or 15 second response, and they
don't catch every misheard question. Microphone, AirPods and cross-app shortcut checks are still on the
[hardware checklist](verification/hardware-checklist.md) as not run.

## Screen help and the annotation arrow

Attach a screenshot, a window, a region (through the macOS screenshot picker), an image or a PDF. In Summon,
**Attach screen** (⌘⇧S) captures the front window, puts "What am I looking at?" in an empty field, and sends
nothing until you press Return. During a voice session it shows the window to Ivy Live instead. Excluded apps
(Trust › Your data) are refused before anything is captured, and secrets are masked.

Share a window and ask, for example, "Find the Export button and point to it in this shared window." When Ivy
uses its `point_at` tool, an arrow comes in from the screen edge toward a highlighted area with a short label.
The overlay lasts about six seconds or until another highlight replaces it. With Reduce Motion on, the arrow
appears without moving.

The arrow uses the last screenshot you shared. It takes no new capture and never clicks. Your clicks pass
through the overlay. If the window moved since the capture, share it again. Each capture has its own image ID
and pixel size, so Ivy can pick the right one when several are attached. Uploaded files and text-only captures
can be discussed but can't place an arrow on your desktop.

If screen capture is denied, the error offers **Open Settings** (Screen & System Audio Recording) and
**Retry Capture**. Retrying only attaches the image; you still send the question yourself.

## Tasks

Choose **File › New Task**, or type `/agent <goal>` in chat. Ivy proposes numbered steps with live statuses
and expandable, redacted tool details. Review the plan and choose **Run this plan**. Approving the plan
approves the order only: each risky step still shows its own card. A plan whose every step is safe (opening
apps, reading) starts at once, without the plan card. Stop (⌘.) ends a running task. After a task
finishes you can type a follow-up to plan the next one from its result. Recent tasks keep their threads.

## Computer control

`/desktop [bundle id] <goal>` in chat or Summon plans a desktop task for one app. The plan card's
**Allow control of <app>** button authorizes that app only. Routine input there then runs without a card:
clicks on ordinary controls, scrolling and one line of typing. Dragging, shortcuts with ⌘, ⌃ or ⌥, Return,
Delete, Escape, text with a line break, and buttons labelled like Delete, Send or Pay still ask every time.
Trust › Done without asking lists what ran without a card. macOS asks for Accessibility the first time.
Stop with the floating panel's Stop button, Escape pressed twice, or ⌃⌥⌘. (Control-Option-Command-Period).
A physical click or key press while Ivy is sending input pauses the task.

While a session runs, a small Ivy leaf shows where Ivy is about to act. It moves to each target before the
card appears, pulses on a click and settles while typing. It is separate from your pointer, ignores clicks, and
is left out of everything Ivy captures. It disappears when you pause, take over or stop, and when the task ends.
With Reduce Motion on it stays still and jumps between targets.

This is wired into the app and covered by offline tests only. It has not been accepted on real apps yet. The
steps are in the [hardware checklist](verification/hardware-checklist.md). In chat or by voice you can also just ask
("type Roblox into YouTube's search"): Ivy proposes the task with its cursor, and it waits on the same card.

## Routines, memory and email

### Routines

The Morning briefing runs once a day at the time you pick, in Settings › Routines. It reads the steps you
picked: today's events from the calendars you named under it, Apple reminders due today, and what is waiting
for you. A briefing carried over from before routines existed starts with the
Apple Reminders step off. One model call with no tools then writes the summary. Anything risky waits under
"Waiting for your review" until you review it on a normal card.

There is no separate "Let Ivy notify you" switch any more: reminders and watches you ask for, routines you
switch on, and a heads-up 10 minutes before each event in the calendars you named notify you (held until quiet
hours end). A finished task shows in Ivy only, without a notification. macOS asks for notification permission
the first time Ivy has something to show.

### Memory

Ivy remembers facts about your projects, people, goals and preferences only when you approve a `remember` card
on the full card or type the fact in Trust › What Ivy remembers. That section lists, edits, deletes and
exports facts.

### Email

Ask something like "What needs my reply today?" and Ivy asks to read the recent Apple Mail inbox (at most the
30 newest messages). A separate model request with no tools reads them; chat gets only its cleaned answer. Ivy
never sends mail. The `mail` tool only opens a draft for you to send yourself.

How each of these resists prompt injection is in the [threat model](06-threat-model.md) (T12, T13, T14).

## Settings and Trust

**Settings** (⌘, or the menu bar's Settings…) is one page, "Ivy Settings":
- **Voice:** the voice shortcut (⌃⌥Space or ⌃⌥⌘Space: hold to talk, tap for Summon) and whether it registered,
  "Hey Ivy", and spoken answer length.
- **Ivy:** personality, answer length, Show Ivy on screen, and **More about you** (emoji, region, about you,
  favourite apps, custom instructions, `/` skills, and export, import or reset).
- **Routines:** Morning briefing on or off and its time; under **Days, steps and review**, the days, steps,
  Run Now and what's waiting for your review; briefing calendars (these also drive the heads-up 10 minutes before each event; clear the field to stop
  heads-ups), and quiet hours.
- **Model:** **Gemini** or **On this Mac**. On this Mac uses Apple's on-device model (macOS 26 or later with Apple
  Intelligence on) for chat, plans, titles, summaries, briefings and desktop steps: no key, no daily limit, and the
  text stays on your Mac. It is smaller than Gemini, can't read images, and has a shorter memory of the conversation,
  so long conversations drop their oldest turns. Voice always uses Gemini Live. If the model can't run, the page says
  why. Ivy loads it in advance, so most replies start within a second.
- **General:** Open Ivy at login, the Gemini API key, and Show Introduction.

The page ends with **Open Trust**, a note on what lives in Trust, and Ivy's version and build.

**Trust** (the menu bar's Trust…, or the link in Settings) is a window with four sections. It reopens on the
last one you used.
- **Allowed without asking:** your session and standing grants, each with Revoke, and the actions Ivy always
  asks about, with the reason. Nothing here can grant anything.
- **What Ivy remembers:** every fact, with where it came from; edit, delete, delete all, add and export.
- **Mac permissions:** each permission's state, with Open System Settings beside any not granted, and Open
  Privacy & Security at the bottom.
- **Your data:** Save conversations, Delete All Conversations (asks first; it can't be undone, and it waits
  while an approval is pending), apps never
  shown to Ivy, Export Diagnostics and Show Data Folder, and the reminders Ivy is holding plus what it did
  on its own.

## App lookup

"Open VS Code" finds `Visual Studio Code.app`. `vscode` and an optional `.app` suffix also work, and the
Insiders edition has its own names. An exact installed name wins, and Ivy never substitutes another edition.
