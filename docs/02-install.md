# Installing Ivy

How to install Ivy from a release disk image, get past Gatekeeper, fix common problems and update.

## Which build

The only published GitHub release is **v1.0.0** (2026-09-29), with one asset, `Ivy-1.0.0.dmg`. Checked with
`gh release list -R Dhruv-Sharma29/Ivy` on 2026-12-20. Its release notes say it needs macOS 14 or later on an
Apple silicon Mac and is not notarized.

Everything built since v1.0.0 (the workspace, companion, tasks, graduated trust, routines, memory, read-only
email and computer control) exists only in source and in local test builds. No v1.1.0 release has been
published. To run the current code, build it from source (see the [README](../README.md#quick-start)).

## Install the release

1. If Ivy is running, finish active work and choose **Quit Ivy**. Closing the workspace leaves Ivy running in
   the background.
2. Download `Ivy-1.0.0.dmg` from the release page, open it, and drag **Ivy** onto **Applications**.
3. Open Ivy from Applications. macOS blocks it the first time (see the next section).
4. Save your Gemini API key in Ivy's settings. It goes to the macOS Keychain.

## "Apple could not verify…"

Ivy is not notarized, so Gatekeeper blocks it on first open. A valid signature checks that the app wasn't
changed; it doesn't make Gatekeeper accept a download.

If you trust this build and its source, click **Done** on the warning, open **System Settings › Privacy &
Security**, and choose **Open Anyway** for Ivy. Authenticate and confirm **Open**. Apple describes the same
steps in [its guide to opening apps](https://support.apple.com/en-us/102445).

A notarized release needs Developer ID signing, notarization and a stapled ticket. See
[RELEASE.md](09-release.md). Which identity will sign a public release is not decided.

## "The application Ivy can't be opened"

Finder's message doesn't say why. Note the Mac's chip and macOS version, then run the installed executable
from Terminal to see the real error:

```bash
/Applications/Ivy.app/Contents/MacOS/Ivy
```

Adjust the path if Ivy is installed elsewhere. Check the signature of the installed copy too:

```bash
codesign --verify --deep --strict --verbose=2 /Applications/Ivy.app
```

Include that output when you report a problem, with personal details and keys removed. Possible causes include
an Intel Mac or an older macOS, a damaged copy, or a signing failure.

One earlier ad-hoc signed local build failed to open on a second Apple silicon Mac. A later
development-signed local build of 1.1.0 (24) with a macOS 14.0 minimum opened there (owner-reported,
2026-12-19). The first error was never captured, so which change fixed it is unknown. Other macOS 14+
versions have not been tried. See [remaining work](history/remaining.md).

## Updating

Quit Ivy before replacing it, then relaunch. Saved keys stay in the Keychain. On its first launch, v1.1 makes a
one-time backup of v1.0 data before loading anything; see [RELEASE.md](09-release.md#v11-testing-and-rollback)
for what it holds and how to roll back. Upgrade and rollback on a real account are still unchecked
(checks 12 and 13 in the [hardware checklist](verification/hardware-checklist.md)).
