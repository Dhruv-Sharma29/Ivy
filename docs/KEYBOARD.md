# Ivy keyboard map

## Anywhere (global; switches in Settings › Voice / General)

Push-to-talk registration changes immediately when its Voice shortcut changes. It is voice-only:
release submits speech and closes PTT capture. The removed Pointer feature has no selection shortcuts
or screen-question menu action. Screen Help remains a separate explicit capture action.
| Keys | Does |
|---|---|
| ⌃⌥Space (hold, default) | Push-to-talk: talk while held, Ivy answers when you let go |
| ⌃⌥⌘S | "What am I looking at?" — captures the front window, opens Ivy with it attached (during a voice session, shows it to Ivy Live) |
| ⌃⌥⌘K | Command bar |

**Settings › Voice › Voice shortcut** also offers **⌃⌥⌘Space**. ⌘⇧Space was the default until macOS 27 gave it to
Apple Intelligence; a saved ⌘⇧Space choice now falls back to ⌃⌥Space. Choosing ⌃⌥⌘Space replaces the default;
Ivy listens for one PTT shortcut at a time. The picker applies immediately. Settings › Voice shows registration
failures, including an already-used shortcut. Quit the conflicting app or choose the other key. The selected PTT shortcut requests exclusive registration.

Global shortcuts avoid ⌘⇧S and ⌘K on purpose: as global hotkeys they would stop working in every other app.

## Menu bar shortcut
| Keys | Does |
|---|---|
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

## Command bar
| Keys | Does |
|---|---|
| Return | Ask (the reply appears in the bar) |
| ⌘Return | Continue in the window |
| Esc | Close |

## Floating Command Bar

Open with **⌃⌥⌘K**. While the bar is focused, **⌘⇧S** (or its screen button) attaches the front
non-Ivy window to the preview tray. It stays unsent until Return submits the message; remove it or
continue in Activity to review it there. This is a local shortcut, so other apps keep Save As.
