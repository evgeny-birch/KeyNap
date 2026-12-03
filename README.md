# KeyNap

A tiny macOS menu-bar app that blocks the keyboard (and optionally the trackpad) while you clean your MacBook.

- **Lock Keyboard** — keys are blocked, the trackpad keeps working. Unlock by pressing and **holding** the on-screen button for 1.5 s (a short accidental touch does nothing). Auto-unlocks after 10 minutes as a failsafe.
- **Lock Everything For 30 s / 1 / 2 / 5 min** — keyboard and trackpad are blocked after a 3-second countdown; input comes back by itself when the timer ends.

## Privacy

KeyNap needs the **Accessibility** permission, which technically allows reading every keystroke. That is why it is self-built and small:

- no network access (no network entitlements, no networking code);
- it never reads key codes or characters — only the *type* of an input event (key / mouse / system key) to decide block or pass;
- it stores exactly two settings: last timer preset and "Launch at Login".

## Safety — you cannot lock yourself out

- The blocking callback lets everything through once the lock's deadline passes, even if the rest of the app is frozen.
- An independent watchdog removes the blocker no later than 2 s after the deadline.
- Hard caps: 5 minutes for "Lock Everything", 10 minutes for "Lock Keyboard" — enforced in two independent places.
- If the app crashes or is killed, macOS removes the blocker immediately.
- **Emergency exit:** press **Touch ID** once — the screen locks and KeyNap ends the session; after logging in, everything works. Long-press the power button as a last resort.

## Build & run

Requirements: macOS 26, Xcode 27+, [xcodegen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), optionally an Apple Development signing identity: `cp Local.mk.example Local.mk` and set your Team ID and bundle id prefix. Without `Local.mk` the app is ad-hoc signed, so the Accessibility grant may need to be re-done after a rebuild.

```sh
make run-release   # Release build (recommended for daily use) — fails if any DEBUG hook leaked in
make build         # Debug build, used by the tests
make run           # Debug build and open
```

The Debug build contains test-only hooks triggered by `KEYNAP_DEBUG_*` environment variables (a Finder/Dock launch never sets them). The Release build has none — `make build-release` checks this.

Note: Accessibility permission is tied to the app's path and signature; the Debug and Release apps are separate entries in System Settings.

First launch: macOS asks for **Accessibility**. Enable KeyNap in System Settings → Privacy & Security → Accessibility. If the prompt was dismissed, use the menu item "Permission Required…".

## Tests

```sh
make test-core          # pure logic (Swift Testing) + wall-clock lint — no permissions needed
make test-app           # app view models, coordinator, menu — no permissions needed
make test-integration   # real event-tap tests on this Mac — needs Accessibility for KeyNap.app
make test               # all of the above
```

Integration tests briefly block input (each ≤ 20 s, usually under a second). Without Accessibility they **fail** with an explicit message — they never skip.

## Known limitations

- **Touch ID / power button** cannot be blocked by software. Pressing it locks the screen — KeyNap treats that as the emergency exit and ends the lock.
- **Fn / 🌐 key** may still perform its system action during a lock (emoji picker, input source, dictation — whatever it is set to). If that bothers you: System Settings → Keyboard → "Press 🌐 key to" → **Do Nothing**. (Known limitation.)
- **Secure Input** (a password field focused, Terminal "Secure Keyboard Entry"): some keystrokes may bypass the blocker. KeyNap shows a warning when this is active.
- **Sleep:** the lock clock does not run while the Mac sleeps. Sleep normally ends the lock; only if the app were hung at that moment would the remaining time resume after wake (still within the 5/10-minute cap). (Known limitation.)
- **External keyboards / mice / trackpads** go through the same system path and are expected to be blocked too, but this is not verified — only the built-in keyboard and trackpad are required.
- The subtype of system-defined events (media keys, extra mouse buttons) is read from an undocumented `CGEvent` field (pinned by a test that fails if Apple changes it).

## License

[MIT](LICENSE)
