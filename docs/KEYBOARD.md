# Ivy keyboard map

## Anywhere (global)

Ivy has two global keys. The voice shortcut's registration changes immediately when you change it in Settings ›
Voice.

| Keys | Does |
|---|---|
| ⌃⌥Space, hold (default) | Push-to-talk: talk while held, Ivy answers when you let go |
| ⌃⌥Space, tap | Summon: released within 0.35 s with nothing said, it sends no audio and no request to Gemini and opens the Summon panel to type |
| ⌃⌥⌘. | Stop the desktop task (registered only while a desktop session runs) |

A quick press where you did speak is still a request, not a tap. While a voice approval waits, a press never
answers or cancels it: a tap opens Summon (its line says an approval is waiting) and a hold does nothing. During a
hands-free or "Hey Ivy" session, a tap opens Summon and leaves the session's turn alone. The ⌃⌥⌘K command bar and ⌃⌥⌘S screen-help hotkeys
are gone: Summon replaced the command bar, and screen help is Summon's **Attach screen** button.

**Settings › Voice › Voice shortcut** also offers **⌃⌥⌘Space**. ⌘⇧Space was the default until macOS 27 gave it to
Apple Intelligence; a saved ⌘⇧Space choice now falls back to ⌃⌥Space. Choosing ⌃⌥⌘Space replaces the default;
Ivy listens for one PTT shortcut at a time. The picker applies immediately. Settings › Voice shows registration
failures, including an already-used shortcut. Quit the conflicting app or choose the other key. The selected PTT shortcut requests exclusive registration.

Global shortcuts avoid ⌘⇧S and ⌘K on purpose: as global hotkeys they would stop working in every other app.
⌘⇧S works only inside Summon, so other apps keep Save As.

## Menu bar shortcut
| Keys | Does |
|---|---|
| Summon | Open the Summon panel (the menu shows ⌃⌥Space, your voice shortcut) |
| ⌘O | Open Activity |
| ⌘, | Open Ivy Settings |
| Trust… | Open the Trust window (no shortcut) |
| ⌘Q | Quit Ivy |

## Activity window
| Keys | Does |
|---|---|
| Return / ⇧Return | Send / new line (`/agent <goal>` plans a task; `/shortcut` expands yours) |
| ⌘N | New conversation (File menu) |
| ⌘O | Open or bring forward Activity |
| ⌘F | Search conversations and tasks (Edit menu) |
| ↑ / ↓ | Move through the timeline when it has focus |
| ⌃⌘S / sidebar toolbar button | Show / hide the timeline |
| ⌘. | Stop the running task (Task menu) |
| File › New Task, Archive, Export | No shortcut |
| ⌘V / drop | Attach images or PDFs |
| ⌘, | Ivy Settings |

## Approval cards
The full card is a sheet on Activity, so these apply to it whatever the timeline shows.

| Keys | Does |
|---|---|
| ⌘Return | Approve ("Do it") — never plain Return, so a stray keypress can't approve |
| Esc | Cancel |

## Computer-control panel
| Keys | Does |
|---|---|
| Esc twice, within 0.6 s, in any app | Stop the desktop task |
| ⌃⌥⌘. | Stop the desktop task (registered only while the panel is up) |

## Summon
Tap ⌃⌥Space, or choose **Summon** in the menu bar. The panel floats in the upper third of the screen with the pointer.

| Keys | Does |
|---|---|
| Return | Send (`/agent <goal>` plans a task and opens it in Activity; `/shortcut` expands yours) |
| ⌘⇧S / Attach screen | Attach the front window, never Ivy's or an excluded app's; nothing is sent until Return |
| Esc | Close (it also closes when you click elsewhere or Ivy becomes inactive) |
| Tab | Move to Attach screen and the mic (with Keyboard navigation on in System Settings) |

The line under the field shows Ivy's latest reply; click it to open that conversation in Activity. When an approval
is waiting, the line says **Approval waiting in Ivy** and opens Activity, where the approval sheet is. Summon never
shows or answers an approval.
