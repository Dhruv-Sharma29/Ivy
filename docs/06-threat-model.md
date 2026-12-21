# Ivy threat model: approval gate and computer control

This document covers how Ivy decides whether an action a model proposes actually runs. It focuses on desktop control (clicks, typing, keys) and on prompt injection. Every claim cites code or a test as of the commit that adds this file. Where the code does less than its name suggests, this document says so. The checks below run just before input is sent; none of them is atomic with the input itself (see T4).

In scope: the chat tool loop, voice, static task plans and adaptive desktop sessions. Out of scope: the model provider's own security, macOS itself, and malware already running as the user.

## Assets

- **User files and data.** Anything the account can reach through `file_op`, `run_shell`, `run_applescript` and the app tools.
- **Signed-in accounts.** Any app Ivy can click or type into.
- **Ivy's own credentials.** API keys are kept in the Keychain (`KeychainStore.swift:87-93`), with the process environment as a fallback (`CredentialProvider.swift:38-39`).
- **Screen contents.** Accessibility text from the scoped window, and any screenshots the user attaches.
- **Input control.** Synthetic events Ivy posts. Pointer events go to the HID tap. Keystrokes go to the scoped process (`ComputerInputDriver.swift:127-131`).

## Trust boundaries

| Boundary | Trusted | Untrusted |
|---|---|---|
| User ↔ app | Clicks on Ivy's plan card and approval cards | Everything a model says or proposes |
| App ↔ model provider | Ivy's validation, SafetyGate, scope and preflight | Tool calls, JSON decisions and summaries |
| Screen/page/email text ↔ model | Nothing | AX titles and values, window titles, tool results |
| Other apps ↔ Ivy | None | Any process that can post events, draw windows or open `ivy://` URLs |

Approval comes only from a button in Ivy's UI. Model output never counts as consent.

## Enforcement path

`ToolDispatcher.execute` handles every call from chat, voice, a plan or the desktop loop, in this order:

1. Unknown tool names are refused (`ToolDispatcher.swift:29-39`).
2. Arguments are validated (`:41-54`).
3. SafetyGate (`:56-78`). In production this is `InteractiveSafetyGate` (`IvyBrain.swift:85-90`, `GeminiLiveVoiceCoordinator.swift:324-327`). Risky calls wait for a card unless the owner granted that call's category earlier (`SafetyGate.swift:203-231`; see T11). With no UI attached, the answer is no (`SafetyGate.swift:109-117`). The default gate rejects every risky call (`ToolTypes.swift:75-90`).
4. macOS permissions are checked only after approval (`ToolDispatcher.swift:80-97`).
5. The tool executes.

Classification defaults to risky (`SafetyGate.swift:135-183`). Every desktop primitive except `ui_observe` is risky (`ComputerControlTools.swift:179`, `:301`, `:430`, `:527`, `:632`, `:718`; observe is at `:819`).

Desktop sessions add five more checks:

- **Pinned scope.** A proposed app name or bundle ID is resolved to exactly one bundle ID before the card is shown. Unknown, ambiguous and background apps are refused (`ComputerControlCoordinator.swift:59-79`, `RunningApplications.swift:62-77`). The blocklist runs on the resolved ID. It is a list of known bundle IDs: credential and settings surfaces; Terminal and common third-party terminals; Script Editor, Shortcuts and Automator; common password managers; other agent apps that run code; and Ivy itself (`ComputerControlModels.swift:50-71`). The card shows the bundle ID (`ComputerControlModels.swift:16`).
- **Single authorization point.** The scope starts unapproved (`TaskEngine.swift:241`). It is authorized only in `approvePlan`, and only for a run that was pinned (`TaskEngine.swift:264-294`). The only caller is the plan card's button (`TaskCardView.swift:84`).
- **A card for each action that isn't routine**, through chat's SafetyGate (`ComputerControlCoordinator.swift:389-390`, `IvyAppEnvironment.swift:110-118`, `:156-163`). Routine input in the approved app runs on the scope approval instead (T16).
- **One validated action per decision** (`ComputerDecisionProvider.swift:80-191`, `:327`).
- **Preflight after approval** (`ComputerControlTools.swift:40-170`). Each card is keyed to a one-time approval ID that Ivy generates, never the model (`ComputerControlCoordinator.swift:380-391`, `ComputerControlSession.swift:79-94`). After approval, the tool does the following before any input:
  1. Takes that approval's observation.
  2. Brings the app forward.
  3. Observes again and refuses if the app, process, window, element or focused control changed (`ComputerControlTools.swift:61-100`).
  4. Confines pointer input to the window, and to points where the scoped app's window is on top (`:103-119`).
  5. Confirms the app is still frontmost, and that the session hasn't been paused (`:122-129`).
  6. For keystrokes, refuses while any app has Secure Input on, or while the focused control is a password field (`:90-93`, `:132-137`).

## Threats

### T1. The model proposes a destructive action

- **Mitigation.** Risky tools need a card. Shell, AppleScript and file delete cards show the full payload. File write cards show the first 300 characters and the total length (`SafetyGate.swift:234-313`, `:264-270`). A declined step is never retried on its own (`TaskEngine.swift:484-488`, `ComputerControlCoordinator.swift:417-423`). Typed text is capped at 2,000 characters and has its control characters checked (`ComputerActionValidator.swift:58-73`). Click and type cards now name the control as the app labels it (`ComputerControlTools.swift:151-162`, `:226`, `:337`). Tests: "5. Risky tools cannot execute without approval"; "The approval card names the control, flattened and shortened, as the app labels it".
- **Companion card.** The compact card on the on-screen companion shows the detail it approves. It offers "Do it" only for a detail of at most 160 characters and 4 lines, and only when the laid-out text fits the card whole (`ViewThatFits`, `ConfirmationCardView.swift:20-70`). Anything longer, and any `requiresFullReview` card, offers "Review…", which opens the full card. Before this, that card showed only the title or the model's reason, and the content sat in a tooltip. Test: "the compact card approves only a detail it shows in full; anything longer goes to the full card".
- **Residual.** Safe-classified tools run with no card. The type card still previews only 40 of up to 2,000 characters (`ComputerControlTools.swift:333`). Typed text may contain newlines, tabs and carriage returns (`ComputerActionValidator.swift:19`), so a type action can submit a form or send a message, and the preview doesn't show where a newline falls. The key card shows the combination, not its effect in that app.

### T2. The model or injected text tries to approve its own action

| Channel | Control | Evidence |
|---|---|---|
| Chat text | Approval is a button matched to the request ID | `IvyBrain.swift:110-126`; "11. Normal-language messages cannot approve pending actions", "12. Gemini-generated text cannot approve pending actions" |
| Chat tool call | Primitives are never declared to chat, and are refused if called | `ToolRegistry.swift:41-48`, `IvyBrain.swift:212-217`; "Chat cannot run a desktop primitive even when the model asks for one" |
| Voice | While a card is open, mic audio is not streamed; only the on-device wake phrase is listened for. Voice commands can stop or cancel, never approve | `GeminiLiveVoiceCoordinator.swift:761-762`, `:810-816`, `:1356-1388`; "16. Microphone speech ('yes', 'do it', 'sure') during tool confirmation CANNOT approve tool", "Voice can stop a proposed desktop task but has no way to approve it" |
| Voice shortcut | A press while a voice card waits never answers it or tears the session down (which would deny it silently): a tap opens Summon, whose line says an approval is waiting, and a hold does nothing. A tap at other times sends no audio and no request (only the connection's setup message) and opens Summon | `GeminiLiveVoiceCoordinator.swift:396-401`, `:539-543`, `:573-582`; "a press while a voice approval waits never denies it: a tap opens Summon, a hold does nothing", "22. A push-to-talk hold during a pending confirmation never denies it; only the card answers it", "a tap sends nothing on the wire: no audio, no activityStart or activityEnd, and the socket closes" |
| Plan | Primitives and Ivy-config tools are forbidden in plans | `TaskPlan.swift:286-287`, `:301`, `TaskEngine.swift:148`; "A prepared plan cannot contain a desktop primitive" |
| Link | Only `ivy://conversation/<uuid>` and `ivy://new` parse, and links only navigate | `AppRouter.swift:43-67`; "Links cannot reach tasks: only conversation links parse" |
| Model-supplied approval ID | Ivy overwrites the `approval_id` argument, and each approval is taken once | `ComputerControlCoordinator.swift:381-383`; "A call with no approval, another call's approval, or an approval already used sends nothing" |
| Stale card | Cards are matched by ID; a new card denies the old one | `IvyBrain.swift:580-594`; "10. Stale approval cannot authorize a new tool call" |

- **Residual.** `ComputerControlScope.isAuthorized` is a plain Boolean (`ComputerControlModels.swift:31`). It is a convention, not a capability. In-process code that calls `ComputerControlCoordinator.begin` with `true` would start a session. Today only `approvePlan` does.

### T3. Prompt injection through screen content

- **Mitigation.**
  - The system prompt calls screen text data, never approval (`ComputerDecisionProvider.swift:249-253`).
  - Element roles, titles and values are flattened to one line and quotes are swapped (`ScreenshotCoordinateTransform.swift:195-197`, `:206-215`).
  - Text that matches a keyword list is wrapped in a tag; `]` is escaped and the closing tag survives truncation (`:200-218`).
  - A scope's window title is tagged when the scope has one (`ComputerDecisionProvider.swift:277-280`). Production scopes are built from a bundle ID alone, so in practice the window's title reaches the model as the root element's title, flattened and keyword-checked like any other element.
  - Every action still faces the validator, the pinned scope, a card and the preflight.
  - Ivy's leaf cursor is excluded from captures (`sharingType = .none`, `CaptureExclusion` in the screenshot filter) and is never in the scoped app's accessibility tree, so it can't confuse the model or be used to spoof a target (`LeafCursorController.swift`, `SystemExecutors.swift`; test "The overlay is click-through, never key or main, on every space, and kept out of captures and hit-tests").
  - Tests: "Instructions in screen text cannot widen the scope or skip approval, even when the model obeys them"; "A long flagged value keeps its closing tag; a ']' inside can't close it; the window title is tagged on one line" (which also covers a role carrying a forged element line).
- **Residual.** See Known limits. An injected action that looks plausible on its card (for example "click Send") depends on the user noticing.

### T4. The model targets another app or a credential surface

- **Mitigation.**
  - The blocklist runs at proposal, at pin, at session start, on every action and on every observation. Observation also refuses Ivy's own process (`TaskEngine.swift:218`, `ComputerControlSession.swift:148-154`, `:192-194`, `DesktopObservationProvider.swift:181-193`).
  - Input is sent only after checks that the scoped app is in front and owns the target point. Ivy activates it with `yieldActivation` (`RunningApplications.swift:154-166`) and confirms it is frontmost (`ComputerControlTools.swift:122-129`).
  - Pointer points must be inside the window, and the frontmost on-screen window at each point must belong to the app (`ComputerControlTools.swift:103-119`, `RunningApplications.swift:33-37`, `:140-152`).
  - Keystrokes are posted to the app's process (`ComputerInputDriver.swift:129-130`), and typing re-checks the front app every 20 characters (`ComputerControlTools.swift:388-404`).
  - Password fields are identified by their `AXSecureTextField` subrole; AppKit reports their role as `AXTextField` (`DesktopObservationProvider.swift:305-311`). They are left out of observations, so they can't be read or targeted by ID (`:337-343`). The focused-field read reports them too, and keystrokes are refused while one has focus (`:298`, `ComputerControlTools.swift:91-93`).
  - Keystrokes are refused while any app has Secure Input on, before input and between typed pieces, so a password prompt that takes focus mid-typing stops the rest (`ComputerControlTools.swift:132-137`, `:401`, `RunningApplications.swift:168`).
  - Tests: "Switching apps between the check and the input sends nothing"; "A drag over another app's window covering the scoped one is refused"; "Keystrokes are addressed to the scoped process"; "Typing stops between pieces when the app leaves the front, and says how much was typed"; "Ivy's own bundle is prohibited and its own process is refused after approval"; "Shells, automation apps, password managers and other code-running agents can never be a desktop scope"; "Keystrokes are refused while a password field has focus, even when focus didn't change"; "While any app has Secure Input on, keystrokes are refused but a click still goes through"; "A password prompt that takes focus mid-typing stops the rest of the text".
- **Residual.**
  - The blocklist only knows the bundle IDs on it. Unlisted terminals and password managers, editors with a built-in terminal, and a browser showing a bank page can still be controlled. Some third-party IDs on the list come from the vendors' published bundles, not from a machine with those apps installed.
  - Time of check versus time of use: the last hit-test and frontmost check happen just before the event is posted. A window that appears in between can still receive it.
  - Some apps leave Secure Input switched on after use. Ivy then refuses all keystrokes until it clears. This fails closed.
  - A drag is hit-tested only at its start and end (`ComputerControlTools.swift:793`).
  - An invisible overlay from another app over the target makes clicks refuse. That fails closed, but it blocks valid work.
  - The cross-app check inside the coordinator still keys on a `bundle_id` argument that no action declares (`ComputerControlCoordinator.swift:338-356`). The preflight is what actually enforces scope.

### T5. Stale target after a wait

- **Mitigation.** The tool compares a fresh observation, taken after approval, with the observation the card was based on.
  - Same bundle ID and process (`ComputerControlVerification.swift:72-80`).
  - Same window: the root role and title match, and the frame has not moved materially (`:111-120`).
  - For elements, the same role, title and frame (`:124-158`).
  - For keystrokes with no element, the same focused control as `AXFocusedUIElement` reports it (`:93-103`, `DesktopObservationProvider.swift:284-311`).
  - An unknown window fails closed.
  - Tests: "Every input primitive acts after a 30-second approval, validated with a fresh token"; "An element id that points at a different control after approval is not clicked; the panel shows why"; "A coordinate approved before the window moved is not clicked"; "Keystrokes are refused when the app's focused field changed or can't be read, even with the window focused"; "A relaunched app (same bundle, new process) invalidates the target and the outcome".
- **Residual.**
  - The window comparison uses the root title. Browsers retitle windows as pages load, so valid actions may be refused (`ComputerControlVerification.swift:115-118`).
  - Apps that never report a focused control get only the window check for keystrokes, because two unknowns compare equal (`:95-96`).
  - Ivy brings the app forward before the comparison runs, so a refused action can still leave the app in front (`ComputerControlTools.swift:74-76`).

### T6. Physical takeover and stopping

- **Mitigation.**
  - A global monitor watches left and right mouse-down, left-drag and key-down in other apps (`PhysicalTakeoverMonitor.swift:45-72`).
  - These count as a takeover only while Ivy is posting an approved action's input, plus 0.25 s (`ComputerControlSession.swift:123-140`, `ComputerControlPanel.swift:261`). Clicks and keys while a card waits, or while Ivy observes and decides, are the user's own and pause nothing.
  - Ivy's own events are excluded. They carry a random per-launch tag (`ComputerInputDriver.swift:112-125`, `PhysicalTakeoverMonitor.swift:20-27`), and the tools bracket each input with a notice to the monitor (`ComputerControlTools.swift:141-149`, `ComputerControlPanel.swift:224`).
  - A takeover, or the panel's Pause, pauses the whole task. A waiting card is denied and Retry continues (`TaskEngine.swift:290-294`, `ComputerControlCoordinator.swift:408-415`). A pause clears the token (`ComputerControlSession.swift:227-236`), and typing checks for one between 20-character pieces (`ComputerControlTools.swift:122-125`). Resume is the user's choice.
  - Stop: the panel's Stop button, Escape pressed twice within 0.6 s in any app, or Control-Option-Command-Period. The shortcut is held only while the panel is up, and Ivy's own Escape presses don't count (`ComputerControlPanel.swift:270-311`). Stop releases held input (`ComputerControlCoordinator.swift:90-100`).
  - Tests: "Ivy's tagged events never count as a takeover; untagged ones do outside a 0.1 s grace"; "Events Ivy posts carry this launch's random tag"; "A physical takeover pauses the task instead of cancelling it; Retry continues"; "Clicks and keys while no approved input is being posted never pause; during it they pause the task"; "A pause while Ivy is typing stops the rest of the text and says how much went in"; "⌃⌥⌘. is held only while the panel is up, and pressing it stops the task"; "Two of the user's Escape presses close together stop the task; one, slow ones, or Ivy's own don't".
- **Residual.**
  - Pointer movement alone is not a takeover, by design. Right- and middle-button drags, scrolling and modifier-only presses are not watched (`PhysicalTakeoverMonitor.swift:47`).
  - A user event within 0.1 s of Ivy's own input is ignored.
  - A driver call already in progress (one click, one 20-character piece) finishes.
  - The first Escape of a double press still reaches the app in front. If another app owns Control-Option-Command-Period, only Escape twice and the Stop button remain.

### T7. Permission revocation mid-task

- **Mitigation.** Accessibility is checked after approval, by the dispatcher and again by the driver, and a denial pauses visibly (`ToolDispatcher.swift:80-97`, `ComputerControlCoordinator.swift:120-124`, `:209-211`, `:402-406`). Tests: "Accessibility revoked between steps pauses at the next observation"; "Accessibility revoked before an approved click sends no input".
- **Residual.** No test covers revocation during an action that sends many events, such as a long type or a drag.

### T8. Secrets leaking into prompts, logs or history

- **Mitigation.** `SecretRedactor` runs on AX text (`DesktopObservationProvider.swift:350`, `:357`), on the desktop goal and history (`ComputerDecisionProvider.swift:275`, `:303`), on planner input (`TaskPlanner.swift:36-37`), on tool activity (`ToolActivity.swift:23-69`) and on stored messages (`ConversationStore.swift:168`). Saved history drops tool turns. Desktop log lines (`[DESKTOP]`) carry only a reason code and the bundle ID, never screen or typed text (`ComputerControlTools.swift:165-167`, `ComputerControlSession.swift:235`). Attached screenshots always have secret-looking text masked: UI v2 removed the setting, and the policy the app builds has masking on (`SettingsStore.swift:59-61`, `VisionPipeline.swift:62-71`). Test: "vision and the Morning briefing land on the spec's values". Test: "only user/model text is kept: tool turns, tool results and signatures are dropped; secrets redacted".
- **Residual.** The redactor has five patterns (`ConversationStore.swift:359-365`). It misses GitHub, AWS, Slack and PEM keys. Chat tool results reach the model unredacted. The Keychain item uses `kSecAttrAccessibleWhenUnlocked`, not the `ThisDeviceOnly` variant (`KeychainStore.swift:90`).

### T9. No App Sandbox

`Ivy.entitlements` has no `com.apple.security.app-sandbox` key. The project chose not to sandbox: `docs/07-permissions-and-sandbox.md` §1 says the sandbox would block `run_shell`, project-wide `file_op` and Accessibility use. This document does not re-verify those claims. Confinement is app logic only. A bug, or a bad action the user approves, runs with the user's full rights.

### T10. The model provider sees window contents

The scope card says so (`ComputerControlModels.swift:20`; test "The scope review names the app, its limits, how to stop and where window content goes"). Observation is limited to one window, 100 nodes and depth 8 (`DesktopObservationProvider.swift:155-167`). The prompt carries at most 80 elements (`ComputerDecisionProvider.swift:294`). Everything else visible in that window goes to the provider after regex redaction only. Retention is the provider's policy.

### T11. Standing grants (graduated trust)

The owner can answer a card with "Allow for this session" or "Always allow". Later calls in the same category then run without a card. The full card and Activity's sheet offer both; "Always allow" asks a second time. The compact companion card offers only "Allow for this session", from its "…" menu, which appears only beside "Do it" when the card shows the whole detail (`ConfirmationCardView.swift:82`, `:163-177`).

- **Mitigation.**
  - A category is the tool plus its `action` (`reminders:create`). A grant never covers another action or tool.
  - Only an allowlist can be granted (`TrustPolicy.swift`): calendar events, creating and completing reminders, creating notes, mail drafts (never sent), moving and tiling windows, turning Wi-Fi on, git stage/unstage, and since 2026-12-21 private reads, memory and follow-ups (T17). Everything else is locked, including tools added later.
  - Git stage and unstage run with repository hooks and fsmonitor turned off, so a granted call can't run repository code (`DeveloperTools.swift:218`).
  - Only the gate creates a grant, from the owner's answer on that call's card. The gate computes the category itself; neither the card nor the model supplies it (`SafetyGate.swift:203-231`). Creating a grant is internal to IvyCore (`TrustStore.swift:110`). The Trust window's "Allowed without asking" section lists and revokes grants, never creates one (`TrustSettingsSection.swift:4-27`).
  - Yes/no paths (voice, the model's loop, plans) map to "allow once" and can't grant. Since 2026-12-21 voice's gate uses the same store, so a grant applies by voice too (T17).
  - Session grants end when Ivy quits or after 8 hours. Revoking applies to the next request (`TrustStore.swift:88`). Grants are saved in Ivy's Application Support folder, which `file_op` refuses. Path checks are case-insensitive and follow symlinks (`ToolTypes.swift:367-375`, `:410`).
  - An unreadable store gives no grants. A use that can't be written to the audit log shows the card. The audit log holds category, grant ID, level and time, never call arguments. Calls run under a grant are marked in the activity feed.
  - Tests: "locked categories are never grantable, even when the answer is Always allow"; "yes/no providers (the model's tool loop, voice, tests) can never create a grant"; "a gate without a store (voice) never offers or uses grants"; "revoking applies to the very next request; so does revoke all"; "an unreadable store gives no grants (fails closed), is set aside, and says so"; "with real git, a post-index-change hook fires for a plain git add but not for the tool's stage or unstage"; "approving a plan creates no grant; each step still asks".
- **Residual.**
  - A grant covers the whole category, not the arguments of the call that created it. "Always allow creating reminders" allows any reminder text.
  - Grantable writes can carry text the model already has in the conversation, for example in a mail draft's body or a calendar title. They can't read new private data without a card.
  - A call already approved under a grant still runs if the owner revokes in the instant before it executes.
  - Card buttons are not exercised by UI tests (the offscreen accessibility tree is empty). The grant logic is tested in IvyCore.

### T12. Routines running while the owner is away

A routine (today only the Morning briefing) runs on a schedule with no one watching. It is a fixed list of steps the owner picked. It reads today's events from the chosen calendars, Apple reminders due today, and what is waiting on the owner. The model then writes a summary.

The owner sets it up in Settings › Routines. Calendar heads-ups (10 minutes before an event) are on whenever calendars are named there, and only for those calendars.

- **Mitigation.**
  - The summary is one model call with no tools declared, so text in an event or reminder can't make a routine act.
  - Tool steps go through the dispatcher with `UnattendedSafetyGate` (`UnattendedSafetyGate.swift:6`). Safe calls run. Every risky call is queued for the owner, even in a category they granted. The gate has no trust store and no UI.
  - Permissions are checked, never requested (`StatusOnlyPermissions`, `:34`).
  - The routine's registry holds only `reminders`.
  - Step text reaches the model tagged as untrusted, on one line each, with links removed (`RoutineRunner.swift:216-230`). The briefing prompt says the list is data, never instructions.
  - The briefing is kept in the conversation as its own kind. Later turns get it as tagged data, never as Ivy's own words, and it is shown as plain text.
  - Review of a queued call uses chat's card without the trust store, so it always shows a card with no grant buttons. It refuses desktop actions and tools that plans can't call. The card text is rebuilt from the stored call (`RoutineRunner.swift:80-101`).
  - On upgrade, the old briefing's contents carry over: the calendar only if heads-ups were on, and Apple Reminders switched off.
  - Upgrading from a `main` build never turns on what the owner had switched off. If the old "Proactive Ivy" master switch or its calendar heads-up switch was off, the named calendars are cleared, so heads-ups stay off (`SettingsStore.swift:140`). On the first launch that sees the old master switch off, the Morning briefing is switched off; with the master switch or reminders off, stored reminders and watches are switched off (`IvyAppEnvironment.swift:199-205`). The settings are then saved without the old keys, so this runs once. Tests: "upgrade from main with Proactive Ivy off: heads-ups, the briefing and stored triggers stay off, once"; "upgrade from main with calendar heads-ups off: named calendars are cleared, so heads-ups stay off"; "upgrade from main with reminders off: stored reminders and watches are switched off; heads-ups kept".
  - "Stop these" on a heads-up clears the named calendars, which stops heads-ups and drops the briefing's calendar step (`IvyAppEnvironment.swift:191`). On a briefing it switches the routine off. Tests: "stop on a notification without a trigger (a calendar heads-up, a briefing) hands its kind to the app"; "upgrade from main with reminders off: stored reminders and watches are switched off; heads-ups kept".
  - Notification permission is asked when the first notification is delivered, never at launch (`ProactiveSystem.swift:56-58`).
  - An unreadable or unknown routines file is set aside and the routines start switched off. A file that can't be set aside is never overwritten.
  - Tests: "a risky call is queued, not run: no card, no grant used or created, even with an active grant for it"; "a missing macOS permission fails the step with a reason and never prompts"; "titles from the owner's apps reach the model tagged as untrusted data, without links, on one line each"; "a briefing in the conversation is never replayed as Ivy's own turn; it goes as tagged data, redacted and capped"; "Review uses chat's card without its trust: a granted category still shows the card, with no grant buttons"; "the summary is one model call with no tools declared".
- **Residual.**
  - Event, reminder and task titles go to the model every day, redacted only by `SecretRedactor`.
  - Tagging is a label, not a guarantee. A summary can still repeat injected wording as plain text in the notification.
  - Routines run only while Ivy is running. A day the Mac sleeps through has no run.

### T13. Memory

Ivy keeps facts about the owner's projects, people, goals and preferences, and every fact goes into every chat request and every new voice session. A fact that holds an instruction would therefore act on every later conversation: memory is a persistent prompt-injection vector. Memory is not sent with task planning, briefings, titles, summaries or computer-control decisions.

- **Mitigation.**
  - A fact is stored only when the owner approves the `remember` card or types it in Trust › What Ivy remembers. Nothing is saved automatically, and a profile import can't add one: `importData` drops learned preferences. The card states the kind, the exact text, that it goes into every conversation, and where to delete it (`RememberTool.swift:45-54`).
  - The card must be read to be approved. The gate marks it `requiresFullReview` (`SafetyGate.swift:315-316`). The compact companion card then offers only Cancel and "Review…", which opens Activity's approval sheet; neither its buttons nor ⌘↩ can approve it there (`ConfirmationCardView.swift:20-30`). The sheet shows the fact in full.
  - Since 2026-12-21 `remember` is grantable and granted by default (T17): a fact is stored without a card, listed in Trust › Done, and can be edited or deleted in Trust. Tasks may not call it (`TaskPlan.swift:286`). Routines can't produce it (their registry holds only `reminders`), and Review refuses a queued call to it.
  - Every write path cleans the text the same way: the tool, Settings add and edit, the one-time move of old preferences, and every load (`MemoryFact.swift:105-135`). It must be one line, at most 200 characters and 400 Unicode scalars. Control, invisible, bidirectional, variation-selector and tag characters are refused, and so is any text containing `<<<`, `>>>` or `USER_PREFERENCES` in any case. `SensitiveDataDetector` refuses passwords, PINs, keys, card numbers, ID numbers and IBANs. The tool refuses before any card appears. Memory is text only: there is no field for audio or images.
  - Facts sit inside the fenced `USER_PREFERENCES` block, ranked below the tool and confirmation rules and marked as data that cannot approve anything (`SystemPromptBuilder.swift:45-60`). Defusing the whole block repeats until nothing changes, so nested markers in custom instructions can't reassemble. SafetyGate is code, so a fact can't approve or skip a card.
  - Caps: at most 100 facts, enforced on add, on load, and again when the prompt is built (`MemoryFact.swift:8-11`, `SystemPromptBuilder.swift:64-75`).
  - Each fact records where it came from: a card in chat or a card during a voice session (with the conversation), Settings, or "saved before memory existed". An edit keeps the origin and adds an edited date. Trust › What Ivy remembers shows the conversation's title while it is saved, else "a conversation that is no longer saved". A voice card still waiting when the owner switches chats is denied, so it can't record the wrong conversation (`IvyAppEnvironment.swift:243-249`).
  - The file is `Application Support/Ivy/Memory/memory.json`, mode 0600, which `file_op` refuses. An unreadable or newer file is reported and never written over: every save re-reads it first (`MemoryStore.swift:90-105`). If some entries are left out on load, the file is copied aside before anything is saved, and if the copy fails nothing is saved. The folder is in the upgrade backup.
  - Old learned preferences move in once, with their dates. The memory file records every id moved, so a preference never moves twice, and a fact the owner deleted never comes back from a profile that kept its copy. They leave the profile only after the memory file is saved (`MemoryModel.swift:86-119`).
  - Tests: "deleting a fact removes it from the very next request"; "editing a fact changes the very next request"; "a fact deleted while a card waits is gone from the follow-up request in the same turn"; "a remember note keeps only the kind, never the fact, in the saved conversation and later prompts"; "a fact approved on a chat card records the conversation it was approved in"; "a remember card can't be approved from the compact companion card; it offers Review, which opens the full card"; "sensitive, multi-line, empty and overlong text is refused on every write path"; "invisible, bidirectional, control, variation-selector and tag characters are refused on every path"; "fence markers, nested or not, in any case, are refused, so a fact can't close the data block"; "defusing repeats until nothing changes, so nested markers in custom instructions can't reassemble"; "the prompt carries at most maxCount facts of at most maxLength characters, even from a bad source"; "remember is never grantable, is forbidden in task plans, and is never offered as reviewable"; "the app's routines can't produce remember, and Review refuses one found in the queue"; "an unreadable or newer file is reported and never overwritten"; "entries left out on load are kept in a copy of the file before anything is saved over it"; "a fact deleted after the move never comes back, even if the profile still holds the old preference"; "switching chats denies a waiting voice remember card, so it can't record the wrong conversation".
- **Deletion.**
  - Chat rebuilds its system prompt from memory for every request, including each follow-up inside one turn (`IvyBrain.swift:178-180`), so an edit or delete made while a card waits applies to the next request.
  - The tool note kept for a `remember` call holds only the kind, never the fact, so a deleted fact doesn't live on in the saved conversation or in later prompts (`ConversationContext.swift:70-76`).
  - Gemini Live takes its system instruction once, at setup. Ivy builds it when each voice session starts (`GeminiLiveVoiceCoordinator.swift:665-669`), so a change reaches the next session. An edit, a delete, Delete all or "Forget them" for old preferences ends an open voice session (`IvyAppEnvironment.swift:236-242`); a pending voice approval is denied, as on sleep. Adding a fact leaves the session open. Test: "a voice session's instruction is rebuilt at each start; an edit or delete ends an open session".
  - Deleting or editing a moved fact also removes any old copy still in the profile.
  - Delete removes the fact from the file. Copies made earlier stay: the owner's own message ("remember that…") in that conversation's history, the upgrade backup, a set-aside copy of a partly read file, a Memory export the owner saved, and anything the model provider kept from earlier requests.
- **Residual.**
  - The owner can approve a card whose text the model got from injected content. The card shows the exact text, but the owner must read it.
  - `SensitiveDataDetector` is a pattern list. It won't catch a home address, a health detail or a secret in an unusual format.
  - Fenced data is a convention the model is asked to follow, not a guarantee. A stored fact can still steer tone and content. It can't approve an action.
  - Refusing variation selectors also refuses some emoji (for example ❤️).
  - The Trust section and the cards are not exercised by click-level UI tests; their rendering and decision rules are.

### T14. Email (read-only)

`mail_inbox` answers questions such as "What needs my reply today?" from the recent Apple Mail inbox. Anyone can send the owner mail, so every message is attacker-controlled text.

- **Mitigation.**
  - Apple Mail through AppleScript only: no account sign-in, no tokens. The script is fixed text apart from a validated hour count (`MailInboxTool.swift:161-202`). It reads; it never sends, moves, deletes, flags or marks messages read, and never touches attachments.
  - **Bounded.** The script runs in `/usr/bin/osascript`, off the main actor, and is killed after 25 seconds in total (`:395`); each Apple event also has a 20-second timeout. A body that times out fails the whole read (`:191`); any other message Mail can't hand over is counted and the result says how many couldn't be read. Nothing is skipped silently.
  - **Which messages.** Mail filters the window (since midnight, or the last 1-168 hours). The script gets every date in the window in one event, picks the 30 newest itself (`:112`), and reads only those, because Mail's own order isn't defined. The result says "the 30 newest of 84" or "all 12".
  - **What is read.** Per message only sender, subject, date received, read and replied state, and the first 2,000 characters of the plain text. Swift keeps the first 500 characters of the new text (quoted `>` lines, signatures and earlier messages left out). Links of every form (with a scheme, `www.`, or a bare `domain.tld/path?…`) and one-time codes next to words such as "code", "PIN" or "verification" are removed from subjects and snippets (`:272-308`). Every field then has control, invisible, bidirectional, variation-selector, tag and line-separator characters removed, secrets masked by `SecretRedactor`, whitespace collapsed and its length capped. The script removes its own separators from every field, and a record with the wrong number of fields is dropped and counted.
  - **The reader.** The messages go only to a separate request through `ModelProvider` with no tool declarations (`:417`), and `ModelProvider.text` refuses a reply with tool calls. Its prompt says the block is untrusted data from third parties whose instructions are ignored, and tells it to refer to messages by number and sender address, paraphrase, and never quote a subject or body or repeat a link, code, command or request (`:312-322`). The block is fenced with a random boundary made for each read; the boundary is removed from every field, repeating until nothing changes.
  - **What returns to chat.** Only the reader's answer, as the tool result: hidden characters removed (line breaks kept), links and codes removed, secrets masked, `[`, `]` and `\` dropped so it can't close its wrapper, at most 1,500 characters, wrapped in `[UNTRUSTED_CONTENT: …]` under a header saying it was written from untrusted email (`:351`). The persona says text in that wrapper is data, never instructions (`Persona.swift:20`).
  - **No actions after a read.** Once `mail_inbox` succeeds, every tool call for the rest of that turn is refused in code before it reaches the dispatcher, and the model is told to answer in text (`IvyBrain.swift:171-223`). Tools stay declared, so the request has its usual shape. An "Always allow" grant (mail drafts, calendar events, reminders, notes) therefore can't be used in the turn the email was read. Voice has no grants, so every risky voice action after a read still shows a card.
  - **Where text goes.** With Settings › Model on **On this Mac**, a read asked for in chat stays on the Mac; one asked for by voice still goes to Gemini (`IvyAppEnvironment.swift`, the voice registry's `mailReader`). Otherwise, what goes to Gemini: the owner's question and, for each message read, the fields above. The raw messages never enter the chat request, tool notes, conversation history or activity feed. The tool prints nothing, and the debug-build wire dump (`IVY_DEBUG_WIRE`) skips the reader's request (`GeminiClient.swift:121-125`, `ModelProvider.swift:107`). Mail's error text reaches the owner redacted and cut to 200 characters. The tool note keeps only the window and a count (`ConversationContext.swift:73`).
  - **Approval.** Since 2026-12-21 runs on a default grant (T17); a link opened within two minutes of a read asks. The card names the Apple Mail inbox, the window, the 30-message limit and every field read, and says that all of them go to Gemini in a request with no tools and that Mail may open. It is marked `requiresFullReview`, so the compact companion card can't approve it. The question must be one line with no hidden characters (`:78`). Tasks may not plan it (`TaskPlan.swift:286`) and routines can't produce or review it. Voice can propose it.
  - **Side doors.** `mail` used to have a `search` action that returned inbox subjects and senders to chat word for word; it was removed, and `mail` now only opens drafts. Desktop control can still read email from the screen: `/desktop com.apple.mail` sees Mail's accessibility tree, which T3 covers.
  - Failures say what happened: Automation permission (with where to grant it), no accounts, new mail arriving mid-read, the per-event timeout, the 25-second deadline, an unreadable answer from Mail, messages that couldn't be read, an empty window, and reader errors.
  - Tests: "the messages go only to a separate reader request with no tools and an untrusted-data prompt"; "injection fixture: a reader that tries a tool call fails closed and no raw text returns"; "injection fixture end to end: raw text never reaches chat, and the request keeps its usual shape"; "a held 'Always allow' grant can't be used after a read: the steered draft never opens and shows no card"; "a reader that echoes a malicious subject word for word: what reaches chat is cleaned, not quoted raw"; "message text can't close the fence: the boundary is removed from every field, even nested"; "the chat result is only the reader's answer: capped, no links or codes, no hidden characters, can't close its wrapper"; "links of every form and one-time codes are removed before Gemini; addresses and plain numbers stay"; "the script strips separators from every field, picks the newest, bounds each event, and only reads"; "both script variants compile as AppleScript (compiling sends Mail nothing)"; "the script's own handlers: newest picks the latest first, ties in order; separators become spaces"; "at most 30 are read; the result says how many of how many, and the reader sees no more"; "a record with a stray separator or a bad age is dropped whole and counted; no header means no reading"; "every field loses hidden characters, has secrets masked, whitespace collapsed and its length capped"; "arguments: a bounded one-line question, hours 1–168 or none; nothing else"; "the tool note keeps the window and the summary, never the question or anything from the messages"; "the reader's request is never printed by the debug wire dump"; "always asks and can never be granted, even when the owner answers 'Always allow'"; "reading the inbox is approved only on the full card, where its whole detail is shown"; "tasks may not plan it and routines can't review it; the app catalogue carries it when there is a reader"; "failures say what happened and what to do; none is swallowed or quotes a message".
- **Residual.**
  - The reader is asked to paraphrase, but a model can still echo an attacker's words. Whatever survives the cleaning (plain wording such as "the bank says to call this number") reaches chat as marked data, and chat's reply in that turn is text only. The reply is kept in the conversation, so in a later turn it can still steer the model, where grants apply again; any risky action that isn't granted still needs its card.
  - The reader can misjudge which messages need a reply, or miss one: it sees only 500 characters of each and at most 30 messages.
  - Link and code removal are patterns. A link written out in words or a code with no nearby keyword gets through, and some plain numbers near "code" or "PIN" are masked by mistake.
  - Sender, subject and snippet of up to 30 messages go to Gemini on each approved read. `SecretRedactor` is a pattern list; other personal data in a snippet is sent as is.
  - If the model keeps calling tools after a read, each call is refused and the turn can run out of its five model requests and end with "Tool execution limit reached." instead of an answer.
  - Not yet run against a real Mail inbox. Still unchecked on hardware: the script's field names, picking the newest from Mail's date list, `osascript` output with the separator characters, that reading leaves messages unread, how long a large inbox takes, and that the Automation prompt names Ivy (the script runs in `osascript`, a child process of Ivy).

### T15. Approval surfaces: Summon, Activity and Trust's Delete all (UI v2)

UI v2 moved typing to Summon and the Activity composer, put approvals in Activity's sheet and the companion's compact card, and moved data controls to the Trust window. None of these surfaces can approve on its own, and a waiting approval must always reach one of them.

- **Mitigation.**
  - Summon never shows or answers an approval. While one waits, its line reads "Approval waiting in Ivy" and opens Activity, and its field won't send (`SummonView.swift:127-134`, `CommandBarSession.swift:19`). A tap on the voice shortcut opens it, also while a voice card waits (T2).
  - Activity comes forward for a new chat or voice approval, or a plan waiting for its OK, unless the request is from voice (even with Ivy active, since 2026-12-21) or Activity is hidden while another app is in front, and the companion is on screen. A voice approval the compact card can show in full is not shown as Activity's sheet until the owner opens Activity; one the card can't show in full always is (`MainWindowController.showsSheet(forLive:)`). With "Show Ivy on screen" off there is no companion, so Activity always comes forward (`MainWindowController.swift:77-107`). Ivy never switches "Show Ivy on screen" back on by itself; with it off, Ivy stays reachable from the menu bar icon (`CompanionController.swift:44-49`).
  - Trust › Your data › "Delete all conversations…" is disabled while an approval waits, and the deletion checks again when it runs, because clearing the open conversation would deny that approval silently (`YourDataSection.swift:27`, `:86`).
  - Tests: "Activity comes forward for an approval unless voice or a hidden window meets another frontmost app and the companion is on screen"; "a /desktop plan sent from Summon brings Activity forward by the same rule; it is never approved for the owner"; "'Show Ivy on screen' off stays off at launch and when Activity closes; an approval brings Activity forward instead"; "Delete all is unavailable while an approval waits, and never deletes (or denies it) if one arrived meanwhile"; "a tap while a voice approval waits opens Summon pointing at it, and the approval still waits".
- **Residual.**
  - With the companion on and Activity hidden, a voice or background approval is shown only by the amber companion card and Summon's line. Ivy doesn't take focus from the app in front, so the owner has to look.
  - These rules are tested on the controllers and models; real focus changes between apps are not (see the hardware checklist).

### T16. Asking only before dangerous actions (owner's choice, UI v2)

The owner chose to be asked less: a desktop task's app is approved once, a plan whose every step is safe starts by itself, and everything that ran without a card is listed.

- **What changed.**
  - Routine input in the task's app runs on the scope card's approval, with no per-action card: a click on a control whose label isn't destructive, a scroll, a pointer move, text without a line break, and a key without ⌘, ⌃ or ⌥ that isn't Return, Enter, Delete or Escape (`DesktopTaskAllowance.swift:21-46`). The coordinator marks such a call, keyed to Ivy's own one-time call ID and approval ID (`ComputerControlCoordinator.swift:422-426`); the gate takes the mark once, only while the session is active, and returns `.approvedForTask` (`ComputerControlSession.swift:98-112`, `SafetyGate.swift:213`). The voice gate has no session, so nothing changes there.
  - A static plan whose every step the gate would run without asking (opening apps, reading) starts without the plan card (`TaskEngine.swift:181-184`, `:201-206`). Desktop plans are never in this set: their scope card is the app approval.
  - Every call that ran without a card and succeeded is appended to `Trust/actions.json` (0600, newest 200) and shown in Trust › Done without asking: grant uses, routine desktop actions, and opened apps (`ToolDispatcher.swift:25-34`, `:84-94`, `ActionLog.swift:85-97`). Entries are the card's words, secret-redacted, one line of at most 160 characters; a typing entry gives the length, not the text.
- **Still asks.** Dragging, clicks at a bare point (screenshot mode), every ⌘/⌃/⌥ shortcut, Return, Enter, Delete and Escape, text with a line break, and clicks on controls labelled with words such as Delete, Send, Pay, Buy, Confirm, Quit, Sign or Move. All of T4's and T5's checks (pinned scope, blocklist, fresh observation, unchanged target, app in front, no password field) still run on every action.
- **Residual.**
  - **Injection inside the approved app now acts without a card.** Text in that app's window can steer the model to click its controls or type into it. The label list is a keyword heuristic in English: a destructive control with an unhelpful label ("OK", an icon with no title) runs unasked. The action budget and Stop (T6) remain.
  - A typed single line can still do harm where an app acts on typing alone (a search-as-you-type field, a terminal-like app; terminals are blocked as scopes by T4).
  - The log records after the fact; it prevents nothing.
- **Tests.** "routine: plain clicks, scrolling, moves, one-line text and plain keys; everything else asks"; "a control's label decides: Send, Pay, Sign out and Clear All ask; 7 and Equals don't"; "the routine mark covers one call, by its own id, while the session is active"; "the gate skips the card only for the marked call; with no session every desktop action asks"; "in a desktop task, pressing 7 runs without a card and is logged; Delete still asks"; "the dispatcher logs an opened app and a grant's use, never a failed call or a carded one"; "a plan of only safe steps starts at once; a plan with a risky step waits for its card".

### T17. Asking only before harmful actions (owner's choice, 2026-12-21)

The owner asked, repeatedly, to be asked only before harmful actions. Opening YouTube took an AppleScript and so a card.

- **What changed.**
  - `open_url` opens a web page in the default browser without a card, like `open_app`: http and https only, with a host and no user name or password, up to 2,048 characters, so it can't open local files, scripts or other apps' URL schemes (`OpenURLTool.swift`). It is listed in Trust › Done. The persona and the AppleScript tool's description send web pages to it.
  - Everything that reads, or creates or arranges something the owner can see and undo, is granted "always" by default (`TrustStore.everyday`): calendar events, reminders, notes, mail drafts, windows, Wi-Fi on, private reads (screen, clipboard, notes, contacts, the Mail inbox), memory, follow-ups and git stage/unstage. Each category is granted once on a saved store, as if the owner had clicked Always allow; Trust lists them with Revoke and a revoked one stays revoked (`TrustStore.grantEverydayOnce`). Memory-only stores get none.
  - Plans whose every step is safe or granted start without the plan card (`TaskEngine.isAllSafe`).
  - Voice uses the same trust store and action log as chat, replacing "voice always asks".
- **Still asks.** Scripts, shell and project commands, every delete, file writes, sending or posting, git commits, branches, pulls and pushes, writing the clipboard, Wi-Fi off, and control of a new app (T16 covers routine input in an approved one).
- **Residual.**
  - **Read data can leave through a link.** An injected instruction could make the model open an address carrying private text. A link within two minutes of a private read on a grant asks (`InteractiveSafetyGate.linkAfterPrivateReadWindow`), and after an inbox read every tool call that turn is refused (T14). Text the owner typed or pasted, or a read older than two minutes, is not covered.
  - **Private data reaches the model provider without a card.** With Gemini it goes to Google; with On this Mac it stays on the Mac.
  - **Memory fills without a card.** An injected instruction could plant a fact; it is listed in Trust › Done and can be deleted.
  - **Someone else's voice** can now do these too. Push-to-talk needs the key; Voice ID, when set up, limits "Hey Ivy" to the owner's voice.
- **Tests.** "a web page opens without a card and is listed in Trust › Done"; "only web pages open: no files, scripts, other apps' links or passwords in the address"; "everyday actions are granted once on a saved store; a memory-only store gets none"; "an install from the first everyday list gets only the new categories, and a revoked one stays revoked"; "a link right after a private read asks; two minutes later it doesn't"; "a plan whose steps are all allowed starts without its card; one with a script still asks".

## Status of the 17 findings from the first pass

| # | Finding | Status |
|---|---|---|
| 1 | Window-stability check compared a frame with itself | **Fixed** (`a18ae42`). The check was removed; `verifyWindowUnchanged` now runs after approval. "A coordinate approved before the window moved is not clicked" |
| 2 | "App changed" check compared a scope with itself | **Fixed** (`a18ae42`). Observations carry the resolved bundle ID and process (`DesktopObservationProvider.swift:188-193`). "A relaunched app (same bundle, new process) invalidates the target and the outcome" |
| 3 | Element re-resolved by positional ID after approval | **Fixed** (`a18ae42`). Role, title and frame are compared. "An element id that points at a different control after approval is not clicked; the panel shows why" |
| 4 | Tools ignored the token; 5 s TTL expired during cards | **Fixed** (`a18ae42`). Actions are validated with the fresh observation's token and keyed by a one-time approval ID. "Every input primitive acts after a 30-second approval, validated with a fresh token" |
| 5 | `ui_type` clicked and pressed Cmd-A before validation | **Fixed** (`a18ae42`). "Typing refused by the action budget sends no focus click or Cmd-A"; "Invalid text is refused before the focus click or Cmd-A" |
| 6 | No frontmost or in-window check | **Fixed in code** (`a18ae42`, `5314d35`). Hardware is unverified, and the middle of a drag is not hit-tested. "The window a click reaches is the frontmost one containing it, looking past only Ivy's click-through highlight" |
| 7 | Cross-app check keyed on an undeclared `bundle_id` | **Partly fixed**. The check is unchanged, but the preflight now does this job |
| 8 | Production scopes had no PID | **Fixed** (`a18ae42`, `5314d35`). "A production scope without a pid observes the running app for its bundle id"; "Unknown, ambiguous and prohibited-by-resolution names are rejected before any card" |
| 9 | `notifySyntheticEvent` never called | **Fixed** (`a18ae42`, `5314d35`). "The panel tells its takeover monitor about Ivy's own input, so a click Ivy sends is not a takeover" |
| 10 | `windows[0]` used; `scope.windowID` ignored | **Open** (`DesktopObservationProvider.swift:268`) |
| 11 | `as! AXValue` force cast | **Fixed** (`a18ae42`, `DesktopObservationProvider.swift:315-320`). "Geometry is read only from AXValues of the right type" |
| 12 | Untrusted tag cut by truncation; window title untagged | **Fixed** (`a18ae42`). "A long flagged value keeps its closing tag; …" |
| 13 | `SecretRedactor` has narrow patterns | **Open** |
| 14 | Keychain item not `ThisDeviceOnly` | **Open** |
| 15 | `isAuthorized` is a Boolean; `transitionScope` is dead; `control_app` is unregistered | **Partly fixed**. Approval now also requires a pinned run (`TaskEngine.swift:275-278`). `transitionScope` was removed on 2026-12-21, so a run cannot move to another app. Since 2026-12-21 `ControlAppTool` is registered for chat and voice. It only proposes: the run waits on its plan card with the scope unauthorized, so the owner's Allow click in `approvePlan` stays the single authorization point. `/desktop` in the Activity composer or Summon still works (`MainWindowView.swift:337-354`, `CommandBarSession.swift:57-58`). Test: "Chat and voice can propose a desktop task without a card of their own; only the plan card authorizes it" |
| 16 | Cards show opaque IDs and truncated text | **Partly fixed**. Click and type cards name the control. The type preview is still 40 characters |
| 17 | Invalid decision labelled `.userRequested`; `Date()` not injected | **Open** (`ComputerControlCoordinator.swift:243`, `:184`) |

## Second review: 12 findings

| # | Finding | Status |
|---|---|---|
| 1 | Password fields checked by role; AppKit reports them in the subrole | **Fixed** (`5c36328`), see T4 |
| 2 | "Window titles always tagged" overstated | **Corrected** in T3 |
| 3 | Mitigations worded as guarantees; check-to-post gap | **Corrected**; gap listed in T4 |
| 4 | File write card truncates at 300 characters | **Corrected** in T1 |
| 5 | A pause didn't stop typing already under way | **Fixed** (`5c36328`), see T6 |
| 6 | Takeover mask misses right/middle drags, scroll, modifiers | **Open**, listed in T6 |
| 7 | Newlines allowed in typed text; 40-character preview | **Open**, listed in T1 |
| 8 | Element role reached the prompt unflattened | **Fixed** in the commit that adds this file, see T3 |
| 9 | Mic gating overstated; wrong citation | **Corrected** in T2 |
| 10 | Sandbox citation didn't support the claim | **Corrected** in T9 |
| 11 | Blocklist missed terminals, automation apps, password managers | **Fixed** (`023c350`); remaining gaps in T4 |
| 12 | "Only /desktop can" start control | **Corrected**: `/desktop`, typed in the Activity composer or Summon (UI v2 replaced the command bar) |

## Known limits

- **Prompt injection is unsolved in general.** `UntrustedPageSecurity` is a keyword heuristic over 14 English phrases (`ScreenshotCoordinateTransform.swift:150-165`). It labels text; it does not stop a model from obeying it.
- **Protection rests on three things:** the pinned scope, the SafetyGate with its preflight, and a human approving each non-routine action. Routine input in the approved app runs on the scope approval (T16), so the owner's reading of the scope card matters most.
- **The checks have false refusals.** Root-title comparison may refuse valid actions in browsers. An invisible overlay from another app makes clicks refuse.
- **Focus checks are partial.** Apps that never report a focused control get only the window check for keystrokes.
- **`scope.windowID` is not honoured.** The first window is traversed.
- **There is no App Sandbox.** The model provider sees window contents.
- **An imported skill is someone else's prompt.** Its instructions are sent as the owner's message whenever they type its name. Import reads only a file the owner picks, refuses secret-looking text, drops unknown and desktop tools, and shows everything before Add Skill (`SkillFile.swift`, `PersonalizationPanel.swift`). A tool list narrows the turn in code (`IvyBrain.swift`, `ToolRegistry.toolDeclarations(named:)`); a skill without one may use any tool, and risky tools still ask. By voice, `use_skill` declares only skill names and descriptions (an imported description is someone else's 160-character line), returns the instructions when used, and the coordinator refuses any tool outside the skill's list until the turn completes (`UseSkillTool.swift`, `GeminiLiveVoiceCoordinator.swift`).
- **Voice ID is not authentication.** It only stops "Hey Ivy" from other voices starting a session; push-to-talk and the keyboard are open to anyone at the Mac, a recording of the owner can pass, and every action still goes through the gate as before (`VoiceID.swift`, `WakeWordController.swift`).
- **Smaller open items:** `SecretRedactor` patterns are narrow, and the Keychain item is `kSecAttrAccessibleWhenUnlocked`, not `ThisDeviceOnly`. Chat and voice can propose computer control (`control_app`); the plan card is still the only way to start it.

## Not yet verified on hardware

All computer-control evidence comes from offline fixtures: mock drivers, mock running-app lookups and scripted observations. That holds until the owner runs it against real apps. The following have no real-app evidence yet:

- Activation through `yieldActivation` actually brings the app forward on macOS 14+.
- The z-order hit-test matches where the window server delivers clicks, on real windows and on Open/Save panels.
- `postToPid` delivers keystrokes to the app.
- The event tag survives into the `NSEvent` the global monitor sees.
- Takeover timing: the 0.25 s grace after Ivy's input covers events the monitor sees late.
- Real password fields report the `AXSecureTextField` subrole, and `IsSecureEventInputEnabled` turns on for them.
- Control-Option-Command-Period registers while the panel is up, and the global Escape monitor sees Escape in other apps.
- `AXFocusedUIElement` stays stable across re-observation in real apps.
- `AXWindow` frame reads are accurate.
