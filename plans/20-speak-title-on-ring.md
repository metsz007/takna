---
status: in-progress
verified-by:
  - test/alarm_speak_test.dart
---

# Plan 20 — Speak the reminder title aloud on the ring (offline TTS)

**Outcome:** When the full-screen alarm rings, Takna can optionally say the
reminder's title out loud once ("Take your medication") using the phone's
on-device, offline text-to-speech — a global opt-in toggle in Settings, spoken
over the quiet opening of the alarm-tone ramp and stopped the instant the user
snoozes, dismisses, or leaves the ring screen.

## Prereq

Composes with **plan 11** (per-reminder sound — the native `playAlarm(soundKey)`
path) and **plan 14** (the alarm-volume ramp). Both are `done`. This plan adds a
**new dependency** (`flutter_tts`) — justified below — and one new
`SharedPreferences` bool. No schema change, no drift regen, no scheduler change.

## Why a new dependency is justified (the ladder)

Nothing installed can speak text. `flutter_local_notifications` posts sounds, not
speech; there is no bundled TTS in the stack, and synthesizing intelligible
speech is not "a few lines" — it needs the platform speech engine
(`android.speech.tts.TextToSpeech` / iOS `AVSpeechSynthesizer`), which is only
reachable through a plugin or hand-written platform channels on both sides.
Writing our own Kotlin+Swift TTS bridge would be strictly more code than the
plugin for the same result, so rung 7 lands on the maintained plugin.

`flutter_tts` is the standard choice: it wraps exactly those two native engines,
speaks **fully on-device with no network** (installed system voices), and so
matches Takna's local-only promise — no data leaves the phone. Add the current
stable `flutter_tts` to `pubspec.yaml` (builder pins the version). That is the
whole cost: one dependency, one instance created only while the ring screen is
alive.
// ponytail: one plugin, not a bespoke TTS channel on two platforms. Ceiling:
// flutter_tts's Android audio-stream control is limited (see the ramp
// interaction below); upgrade path if that ever bites is a thin native channel,
// not now.

## Design decisions

- **Global opt-in, not per-reminder.** One `SharedPreferences` bool
  `speakTitle` (default **false** — it is an accessibility / hands-busy aid, not
  something to surprise every user with). A per-reminder column would need a
  schema bump, a `build_runner` regen, an Add/Edit control, and backup handling
  — all to answer a question ("read this one aloud?") almost nobody wants to vary
  reminder-by-reminder. Ship the global toggle; per-reminder is a future item.
  // ponytail: global bool over a `speakTitle` DB column. Upgrade path if users
  // ask for per-reminder — a nullable bool column read in AlarmScreen exactly
  // like plan 11 reads `soundKey`; the speak call already sits in AlarmScreen so
  // the swap is localized.
- **The title comes from the payload, not the DB.** `parsePayload(widget.payload)`
  already yields `.title` synchronously in `AlarmScreen.initState`, so speaking
  needs no DB round-trip and does not race the existing `getById` soundKey fetch.
  A missing/blank title → nothing to say → no speech (guard).
- **Speaks once, ~1.2s after the ring opens, on top of the ramp's quiet floor.**
  Plan 14 starts the alarm ringtone at `RAMP_START = 0.4f` and only steps up
  every `RAMP_STEP_MS = 3_000` ms. Firing the utterance ~1.2s in lands it
  entirely inside that first sub-3s window while the alarm is at its
  **quietest** — the most intelligible moment — and never during the louder
  climb. The delay is also real TTS-engine warm-up: Android's `TextToSpeech`
  initializes asynchronously, and a `speak` issued before the engine is ready is
  silently dropped, so a short delay is required regardless. One short delay
  serves both. // ponytail: no ducking of the native ringtone. We do NOT
  coordinate "TTS started → dip Ringtone.volume in Kotlin → restore ramp"
  (cross-boundary state machine); the ramp's 0.4 floor is the free quiet window.
  Upgrade path if the title is still masked on real devices — a `duckAlarm`/
  `unduckAlarm` pair on the existing `takna/settings` channel that scales
  `ringtone.volume` down for the utterance; add only if the device check fails.
- **The alarm keeps ringing during speech — both play.** The native looping
  ringtone (Kotlin `playAlarm`) is untouched; TTS mixes over it. This is
  deliberate: the alarm's job is to wake, the spoken title's job is to inform
  *which* reminder — losing the alarm tone under speech would weaken the core
  promise. No change to `MainActivity.kt`.
- **Stop on every exit path.** `flutter_tts.stop()` on Dismiss, on Snooze, and
  in `dispose()`; and the pending speak `Timer` is cancelled on all three so an
  exit *before* the 1.2s elapses never fires a stray utterance after the screen
  is gone (`mounted` is also guarded in the callback). Mirrors how the screen
  already pairs `playAlarm`/`stopAlarm`.
- **Android-first; iOS is honest best-effort.** The full-screen ring
  (`AlarmScreen`) is an Android `fullScreenIntent` behavior — on iOS the OS
  plays the notification's critical/time-sensitive sound and does **not**
  autonomously launch `AlarmScreen` from the background. So on iOS the title is
  spoken only if/when the user taps the notification and `AlarmScreen` actually
  mounts in the foreground. `AVSpeechSynthesizer` is on-device/offline, so the
  code path works there — it just won't fire from a background alarm. Stated,
  not faked; iOS speech is a manual check, not a guarantee.

## Context (files this touches)

- `pubspec.yaml` — add `flutter_tts` (current stable).
- `lib/features/reminders/presentation/screens/alarm_screen.dart` — the core
  change: a `FlutterTts` field, a `bool _speakEnabled` read from prefs, a speak
  `Timer`, the delayed one-shot `speak(title)` in `initState`, and `.stop()` +
  timer-cancel in `_dismiss`, `_snooze`, and `dispose`.
- `lib/features/settings/presentation/settings_screen.dart` — one new row in the
  **Defaults** `TkCard` (after "Default snooze", ~line 113): "Speak title on
  ring" with a `TkSegmented<bool>` On/Off writing `prefs.setBool('speakTitle', …)`
  — reuses the exact widget/pattern already in that card, no new UI component.
- `test/alarm_speak_test.dart` — **new** (sits beside `alarm_snooze_test.dart` /
  `alarm_dismiss_test.dart`, which already show how to mock the `takna/settings`
  channel and drive `AlarmScreen`).

Not touched: `MainActivity.kt` (ringtone/ramp unchanged), `notification_service.dart`,
`scheduler.dart`, the database, providers, routing.

## Steps

1. **Add the dependency.** In `pubspec.yaml` under `dependencies:` add
   `flutter_tts:` at the current stable version; `flutter pub get`. No native
   config needed — the plugin autolinks the system engines.

2. **Speak on ring — `alarm_screen.dart`.** In `_AlarmScreenState`:
   - Add fields:
     ```dart
     final _tts = FlutterTts();
     Timer? _speak;
     ```
   - In `initState`, alongside the existing payload/soundKey work, read the pref
     and (if on) schedule one utterance inside the ramp's quiet floor:
     ```dart
     final title = p.title.trim();
     if (title.isNotEmpty) {
       SharedPreferences.getInstance().then((prefs) {
         if (!(prefs.getBool('speakTitle') ?? false) || !mounted) return;
         // ~1.2s: lands in plan 14's <3s RAMP_START window (alarm at its
         // quietest) and gives the TTS engine time to initialize.
         _speak = Timer(const Duration(milliseconds: 1200), () {
           if (mounted) _tts.speak(title);
         });
       });
     }
     ```
     Speaking uses the device default voice/language (no `setLanguage` call —
     the system voice is correct for the user's locale and one less thing to get
     wrong). // ponytail: default voice, rate, and pitch. A voice/speed picker is
     YAGNI until asked.
   - In `_dismiss` and `_snooze`, before `context.go('/')`, cancel and stop:
     ```dart
     _speak?.cancel();
     _tts.stop();
     ```
   - In `dispose`, alongside `_native.invokeMethod('stopAlarm')`:
     ```dart
     _speak?.cancel();
     _tts.stop();
     ```
   Add imports: `package:flutter_tts/flutter_tts.dart`,
   `package:shared_preferences/shared_preferences.dart`.

3. **Settings toggle — `settings_screen.dart`.** In the **Defaults** `TkCard`,
   after the "Default snooze" `TkSegmented` (~line 113), add a divider `Container`
   (copy the one at line 99) then:
   ```dart
   Text('Speak title on ring', style: body(13.5, FontWeight.w600, t.ink)),
   const SizedBox(height: 10),
   TkSegmented<bool>(
     options: const [false, true],
     value: prefs.getBool('speakTitle') ?? false,
     labelOf: (v) => v ? 'On' : 'Off',
     onChanged: (v) async {
       await prefs.setBool('speakTitle', v);
       setState(() {});
     },
   ),
   ```
   No new widget, no provider — same `prefs`-in-`setState` pattern the rest of
   the card uses.

## Done when

- `test/alarm_speak_test.dart` (new) passes — it mocks the `flutter_tts`
  `MethodChannel` (record every `(method, args)`), the existing `takna/settings`
  channel (as `alarm_snooze_test`/`alarm_dismiss_test` already do), and uses
  `SharedPreferences.setMockInitialValues`:
  - **Enabled → speaks the title once:** with `{'speakTitle': true}`, pump
    `AlarmScreen` with a payload whose title is `Take meds`, advance past the
    1.2s timer (`tester.pump(const Duration(seconds: 2))`), and assert exactly
    one `speak` call was recorded with argument `Take meds`.
  - **Disabled → never speaks:** with `{'speakTitle': false}`, after the same
    pump, assert no `speak` call was recorded.
  - **Stops on dismiss:** enabled, then tap **Dismiss** — assert a `stop` call
    was recorded (the utterance is cut, not left hanging).
  - **Exit before the delay is silent:** enabled, tap **Snooze** *before*
    advancing the timer, then advance past 1.2s — assert `speak` was **never**
    recorded (the timer was cancelled), guarding the stray-utterance-after-leave
    case.
- `flutter analyze` clean; all existing suites still pass (the `takna/settings`
  contract and the Snooze/Dismiss flow are unchanged, so `alarm_snooze_test` and
  `alarm_dismiss_test` stay green).
- [ ] Manual (Android device, `speakTitle` **on**): trigger an alarm → about a
  second in, the phone speaks the reminder's title once, audibly over the
  still-quiet start of the alarm ramp; the alarm tone keeps ringing.
- [ ] Manual (Android, `speakTitle` **off**): trigger an alarm → nothing is
  spoken (default behavior, no regression).
- [ ] Manual (Android): during/after speech, press **Dismiss** and (separately)
  **Snooze** → speech stops immediately and does not resume; the alarm stops as
  before.
- [ ] Manual (Android, offline): put the phone in airplane mode and trigger a
  speak-on alarm → the title is still spoken (confirms the engine is on-device).
- [ ] Manual (Android, ramp check): confirm the spoken title is intelligible and
  not buried under the alarm tone. If it *is* masked on this device, that is the
  signal to take the `duckAlarm` upgrade path noted above — do not adjust the
  1.2s blindly.
- [ ] Manual (iOS device, best-effort): with `speakTitle` on, tap an alarm
  notification to open the ring screen → the title is spoken. (Autonomous
  background speech is not expected on iOS — see the iOS decision above.)

## Out of scope

- **Per-reminder speak toggle / per-reminder spoken text.** Global bool only;
  upgrade path is a DB column read where `soundKey` is (plan 11). Add when asked.
- **Voice, rate, pitch, or language pickers.** Device default voice only.
  // ponytail: a settings sub-screen for TTS voice is a whole feature; not v1.
- **Ducking / pausing the native alarm ringtone during speech.** The ramp's
  quiet floor is the free window; the `duckAlarm` channel method is the named
  upgrade path if a real device shows the title is masked.
- **Repeating / nagging speech** (re-saying the title every N seconds, or on each
  nag re-ring from plan 06). Spoken once per ring-screen open.
- **Reading the body/notes or the time** aloud — title only.
- **Guaranteed iOS background speech.** iOS speaks only when `AlarmScreen`
  actually mounts (foreground tap-through); no attempt to synthesize speech from
  a background notification.
- **A TTS-engine-missing fallback UI.** If a device has no TTS engine installed,
  `flutter_tts.speak` is a silent no-op and the alarm still rings normally — good
  enough; no "install a voice" prompt. // ponytail: add a prompt only if users
  on voice-less devices actually report confusion.
