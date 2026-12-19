# Hardware checklist

Physical checks that offline tests cannot cover. Mock audio, socket and hotkey services pass in
`swift test`; that is **not** hardware acceptance and is not recorded here.

Each result is pass, fail or n/a, with the date and the Mac it ran on. A result is filled in only after
the check was run by hand. A fail links its follow-up note.

**Build under test:** 1.1.0 (24), Apple Development-signed (`d59fe09`).
**Before starting:** quit every other Ivy copy, install the build, confirm About shows the build above,
and check Settings → General shows the push-to-talk shortcut as registered.

| # | Check | Steps | Expected | Result |
|---|---|---|---|---|
| 1 | Push-to-talk over another app | Focus Safari or TextEdit. Hold ⌘⇧Space, ask a short question, release. | Listening shows while held; mic closes on release; Ivy answers once. | not run |
| 2 | Interrupt a reply | While Ivy answers, hold ⌘⇧Space again, ask a new question, release. | Old reply stops; new question answered once. | not run |
| 3 | Release edge cases | Quick silent press; release Space before the modifiers; then the reverse; then Stop. | Input closes every time; no extra turn; holding never reconnects. | not run |
| 4 | Key release during approval | Ask for something that needs approval; release while the card is up. | Card stays; nothing approved; Cancel / Do it still work. | not run |
| 5 | Built-in microphone | Use the Mac's own mic for checks 1–2. | Recognised and answered. | not run |
| 6 | AirPods | Connect AirPods, repeat check 1. | Input and reply both use AirPods. | not run |
| 7 | Device switching | Start a reply on speakers, connect AirPods mid-reply, then disconnect them. | Audio follows the device; no hang; next PTT works. | not run |
| 8 | Grants survive a rebuild | Rebuild with `scripts/run-ivy-app.sh`, relaunch, use PTT. | No new microphone, speech or Keychain prompt. | not run |
| 9 | Screen-capture permission | Revoke Screen Recording for Ivy, ask a screen question, then grant it. | Clear recovery message while denied; works once granted. | not run |
| 10 | Multiple displays | With a second display, drag the companion to it, relaunch, ask a screen question. | Placement restored; captions and approvals stay onscreen; capture targets the right display. | not run |
| 11 | Companion dragging | Drag the companion to each screen edge, including the top. | Reaches the usable top edge; never leaves the screen. | not run |
| 12 | v1.0 → v1.1 upgrade | In a second macOS user account: install v1.0.0, save a Gemini key, then install the new build over it. | Key still works after a single Keychain prompt; settings kept. | not run |
| 13 | Rollback | In the same account, reinstall v1.0.0. | v1.0 launches; no data loss. | not run |

## Other owner steps, deferred

- ~~Second Mac launch failure~~: the new DMG launches on another Mac (owner-reported 2026-12-19); see
  [tasks/remaining.md](../../tasks/remaining.md).
- ~~Signing certificate~~: decided 2026-12-19. Releases stay signed with the personal Apple Development identity,
  not notarized. The college certificate can't sign releases; it is optional, for local builds on the owner's Mac.
- **Release v1.1.0** (deferred until the other tasks are done): approve the draft notes in `dist/release-v1.1.0/`.
- **Computer control (wired in source; real-app acceptance).** Rebuild with `scripts/run-ivy-app.sh`.
  In chat type `/desktop com.apple.calculator add 2 and 2`, read the card, press "Allow control of
  Calculator", grant Accessibility when macOS asks, then Retry. Approve each click; confirm the result.
  Repeat with `/desktop com.apple.TextEdit type a shopping list` on a new unsaved document. Then check:
  panel Stop mid-task (open approval card closes); Escape twice in another app stops the task, and so
  does ⌃⌥⌘.; clicking in another app while an approval card waits does not pause; grabbing the mouse
  or typing while Ivy types a long text pauses it and stops the typing (Retry continues); turning
  Accessibility off mid-task pauses with Open Settings.
- **Demo video** (week 9).
