# Mirza keyboard for iOS

A Persian and English keyboard for iPhone with a microphone key: the user speaks and
the text is typed in any app, through the Mirza live dictation service. It is the iOS
counterpart of the Android Mirza voice keyboard (online dictation only, step I1 of the
plan in the `mirza` repository, `docs/DESKTOP_IOS_DICTATION_PLAN_2026-11.md`).

**Status: first complete version, built and tested on the iOS Simulator in CI only.
It has never run on a real iPhone.** See "What was verified" and "Not verified".

## How it works

iOS does not let a keyboard use the microphone. So there are two parts:

- **The keyboard** (`Keyboard/`, a custom keyboard extension): Persian and English
  letters, numbers and symbols, space, half-space, return, delete (hold to repeat), the
  globe key, and a microphone key with a line of text above the keys.
- **The app** (`App/`): sign-in with the Mirza account, the dictation session, hours
  left of the subscription, settings, the last 10 writings, and a setup guide.

The flow of a dictation:

1. The user presses the microphone key. If no dictation session is on, the keyboard
   opens the app (`mirzakeyboard://dictate`). The app turns the session on and shows
   «حالا به برنامهٔ قبلی برگردید و دوباره روی میکروفون بزنید».
2. While the session is on, the app stays alive behind the other app with the
   microphone ready (background audio). Audio leaves the phone only between a press on
   the microphone key and the next press.
3. The keyboard writes a command (`start` / `stop`) into the shared App Group folder
   and posts a system-wide (Darwin) notification. The app runs the dictation over the
   live socket and writes the words so far, and then the final text, into the same
   folder. The keyboard shows the words so far above the keys and inserts the final text
   (with a space in front when needed).
4. The session turns itself off after 5 minutes without a dictation (15 or 60 by
   choice). One dictation is stopped after 10 minutes.

## Layout

| Path | What |
|---|---|
| `MirzaCore/` | Swift package, no dependencies: the live socket protocol, the dictation session, sign-in (OAuth code + PKCE), token renewal, the Keychain store, errors and their Persian sentences, subscription, cleanup request, the app-keyboard shared state, the `PersianItn` port. Unit tests with a mocked `URLProtocol` and a fake socket. |
| `App/` | The SwiftUI app. |
| `Keyboard/` | The keyboard extension (UIKit). |
| `Shared/` | Code compiled into both: notifications, the shared folder, the key layout. |
| `AppTests/` | App unit tests: the app's side of a dictation from the keyboard's command to the inserted text (fake microphone, socket and server), key layout, settings, audio conversion. |
| `project.yml` | The XcodeGen project description. The `.xcodeproj`, the `Info.plist` files and the entitlements are generated from it and are not in git. |

## Run it

On a Mac with Xcode 16 or newer:

```sh
brew install xcodegen
xcodegen generate
open MirzaKeyboard.xcodeproj
```

Choose the `MirzaKeyboard` scheme and an iPhone simulator, then Run. On the simulator
the keyboard can be added in Settings and typed with; the microphone of the simulator
is the Mac's.

Tests:

```sh
swift test --package-path MirzaCore        # the core, on macOS or Linux
xcodebuild build test -project MirzaKeyboard.xcodeproj -scheme MirzaKeyboard \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

CI (`.github/workflows/ci.yml`) runs the core tests on Linux and on macOS, generates
the project, builds the app and the keyboard for the simulator and runs the app tests.

## What works (in code)

- Sign-in: OAuth authorization code with PKCE (S256) in the system sign-in sheet,
  client `mirza-keyboard`, redirect `app.getmirza.keyboard:/oauth`; tokens in the
  Keychain (access group shared with the keyboard); renewal with the refresh token; only
  a clear refusal (400, 401, 403) signs the user out, network trouble never does.
- Live dictation with the same messages as the desktop app and the Android keyboard:
  config with `purpose: "dictation"` and an `attempt_id`, 100 ms audio frames,
  `{"type":"end"}`, `partial` / `final` / `finished` / `session` / `error`, close codes
  4401 / 4402 / 4403, `insufficient_quota`, `subscription_exhausted`, `session_over`.
  Text recognised before a failure is still inserted.
- Recovery of a broken live link, as on Android: up to 3 new links while the user speaks
  (each new link gets the whole recording again, under the same `attempt_id`, so the
  dictation is charged once). If no link holds, the recording goes on and is sent as one
  WAV file when the user stops (upload to the media service, `POST /transcribes`, poll
  every 1.5 s for up to 180 s). The same one-file send is used when the link breaks
  after the user stopped, or the server never says it is finished. If that fails too,
  the words already recognised are inserted and the user is told the end may be missing.
  The recording is kept in memory only, at most 10 minutes.
- Where a dictation is paid from (`session` message), with the Android texts.
- Hours left of the subscription (`GET /dictation/subscription`). **No buying in the
  app**, and no sentence sends the user to buy elsewhere (App Store rules).
- Cleanup: off / fast (default) / precise; if it fails the raw text is inserted.
- Settings: cleanup, spoken languages (Persian and English / Persian / English), the
  idle time of the session.
- The last 10 writings, kept on the phone only, with copy.
- Everything the user reads is Persian, right to left.
- Logs (`os.Logger`, subsystem `app.getmirza.keyboard`) hold event names, the
  dictation id (the same id the server keeps as `attempt_id`) and sizes; never the
  text, the audio or a token.

## What was verified

- `MirzaCore`: 99 unit tests, on Linux (Swift 6.0) and on macOS in CI.
- The app, the keyboard extension and the app tests compile for the iOS Simulator
  (Xcode 26, iPhone 17 simulator) and the 22 app tests pass in CI. The app tests run
  the app's side of a dictation with a fake microphone, a fake socket and a fake
  server; they do not run the keyboard, the real microphone or the real server.

## Not verified (no iPhone, no Apple account yet)

Nothing below has run on a device. Each is a real risk until tested on an iPhone:

- **Opening the app from the keyboard.** iOS has no supported call for it; the keyboard
  uses the usual technique (the application object up the responder chain). It may
  break with an iOS release, and App Review can object.
- **Coming back to the previous app.** iOS gives no call for it: the user goes back
  with the "back" mark at the top-left or by swiping. Wispr Flow works the same way.
- **Staying alive in the background** with the microphone ready (`UIBackgroundModes:
  audio`): the orange microphone dot stays on while the session is on. App Review may
  ask why; the answer is the session model above. A phone call or another recording app
  ends the session.
- The live socket on `URLSessionWebSocketTask` (the handshake refusal, close codes),
  the Keychain access group, the App Group folder, Darwin notifications between the two
  processes, the sign-in sheet against the real sign-in server, the microphone format
  on real hardware, the look of the keys on real screens.
- The sign-in server must accept the redirect `app.getmirza.keyboard:/oauth` for the
  client `mirza-keyboard` (the Android keyboard uses the same pair).

## Known limits of this version

- Online only. No offline model yet (the plan's next iOS step), so `PersianItn` is
  ported and tested but not used.
- A recording that could not become text is not kept for a later try (the Android
  keyboard keeps it on the phone and tries again later).
- The keyboard is basic: no long-press variants, no auto-capitalisation, no word
  suggestions, no key sounds, no iPad layout, portrait only. `ء ئ أ ؤ` are on the
  symbols page.
- Without "Allow Full Access" the keyboard types but cannot dictate (it cannot reach
  the app's shared folder).
- The words so far are shown above the keys, not inside the text field; only the final
  text is inserted.
- A text that arrives more than 60 seconds after the keyboard was closed is not
  inserted; it is in the app's recent writings.

## What the owner must do to ship

1. **Apple Developer account** under the company outside Iran (the plan's decision),
   with legal advice on sanctions.
2. In the account, register:
   - bundle ids `app.getmirza.keyboard` (app) and `app.getmirza.keyboard.extension`
     (keyboard);
   - the App Group `group.app.getmirza.keyboard`, turned on for both ids;
   - Keychain Sharing for both (group `app.getmirza.keyboard.shared`).
3. Put the team id in `project.yml` (`DEVELOPMENT_TEAM`), run `xcodegen generate`,
   and let Xcode manage signing.
4. Add App Store texts and screenshots. (The app icon is the Android keyboard app's
   icon, `App/AppIcon.svg`.)
5. Test on a real iPhone: the whole "Not verified" list above, first of all dictation
   in Notes through the keyboard (the plan's "done when" for I1).
6. Upload to TestFlight (Xcode › Product › Archive), test with a few users, then send
   to App Review with a note that explains the microphone session and full access.
7. App Store rules on digital goods: the subscription is not sold in the app. Decide
   with legal advice how iOS users get a subscription (the site, or in-app purchase).
