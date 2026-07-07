---
status: in-progress
verified-by:
  - test/alarm_flash_test.dart
---

# Plan 35 — Flash on ring (accessibility)

**Outcome:** When a global "Flash on ring" setting is on, the full-screen alarm
ring UI *visually* pulses while it rings — a bright amber wash fades in and out
over the screen, and (best-effort) the camera flashlight blinks on the same
beat. For a hearing-impaired user, or anyone in a loud environment, the alarm
now signals through sight, not just sound. Off by default; when off the ring
screen looks and behaves exactly as today. The pulse never blocks Snooze/Dismiss
and never touches the alarm sound path — a device with no flash unit, or a torch
that's busy, silently just does the screen pulse.

## Prereq

None new. Plan 05 (the ring screen), plan 13 (scrollable ring body), plan 14
(the native volume ramp — this reuses its `Handler`/guard idiom and the existing
`takna/settings` MethodChannel), and plan 20 (`speakTitle` bool pref + its
`TkSegmented` toggle, which this copies verbatim) are all done. No schema/DB
change, no new dependency, no new Android permission (`CameraManager.setTorchMode`
needs none), no scheduler/notification change.

## What already exists (traced)

- **The ring screen is already on and visible when it rings.** It's launched
  full-screen over the lock screen by the notification's full-screen intent
  (`alarm_screen.dart:16-17`), so the screen the pulse animates is the surface
  the user is already looking at. That's why a *screen* flash is the primary
  signal and needs zero new capability — the phone is awake and showing this
  view whenever it fires.
- **The always-run prefs read to hang the flag off.** `alarm_screen.dart:95-100`
  already does an ungated `SharedPreferences.getInstance().then((prefs) {...})`
  in `initState` (the snooze-presets load) — not gated on a non-empty title like
  the `speakTitle` block above it (lines 84-91). `flashOnRing` reads here, in the
  same `setState`, for free. `getInstance` is cached, so this call is already the
  second one in `initState` (comment at 92-94) — no extra I/O.
- **The pulse/animation idiom is already in the file.** `_Pulse`
  (`alarm_screen.dart:351-375`) is a `SingleTickerProviderStateMixin` that
  `..repeat(reverse: true)` on a 900ms controller — the exact "ping-pong a value"
  pattern the flash overlay reuses. And `_tick` (line 30, 49) shows the
  `Timer`/`setState` idiom already living in this State.
- **The native channel + timed-loop idiom is already there.** `MainActivity.kt`
  handles the `takna/settings` channel (line 32), already owns a `Handler`
  (`rampHandler`, line 28) that posts a *timed loop* mutating the ringtone, and
  already **guards an API level** before touching a newer API
  (`Build.VERSION.SDK_INT >= Build.VERSION_CODES.P`, line 64) and already tears
  its loop down in both `stopAlarm` (78-81) and `onDestroy` (88-92). A `setTorch`
  method drops straight into the same `when` block and copies all three habits.
  `setTorchMode` is API 23+ and requires **no permission** — so the torch is
  trivially reachable here; it is **not** deferred.
  // ponytail: torch stays a *stateless* native one-shot — `setTorch(on)` flips
  // the LED and returns. The blink *cadence* lives in Dart next to the screen
  // pulse (one timer drives both), so the two signals are synchronized for free
  // and the native surface is ~10 lines with nothing to keep in sync. A native
  // blink loop (second Handler) would duplicate the cadence in two languages.
- **The settings toggle to copy.** `settings_screen.dart:164-174` — the "Speak
  title on ring" `TkSegmented<bool>` bound to `prefs.getBool('speakTitle')`.
  "Flash on ring" is the same widget with a different key, added right after it
  in the same Defaults `TkCard`.
- **The ring surface + signal color.** Background is `Color(0xFF173B44)`
  (`alarm_screen.dart:158`); the amber accent `Color(0xFFE0A43B)` (line 156) is
  the alarm's existing signal color. The flash reuses amber as the bright pole —
  on-brand, high-contrast, and already a local const.
- **The test harness to copy.** `alarm_speak_test.dart` already pumps
  `AlarmScreen`, sets `SharedPreferences.setMockInitialValues`, stubs the
  `takna/settings` channel, and advances timers to assert channel traffic — this
  plan's test is that file with the mock handler upgraded to *record* calls
  (like `alarm_challenge_test.dart:70-76` does) so `setTorch` can be asserted.

## Context (files this touches)

- `lib/features/reminders/presentation/screens/alarm_screen.dart` — read the
  `flashOnRing` pref in the existing presets `.then`; add a `bool _flashOn` +
  `Timer? _flashTimer` that ping-pongs while ringing, driving both the overlay
  and `setTorch`; wrap the body in a `Stack` with one amber `AnimatedOpacity`
  overlay; force the torch off in `dispose`.
- `lib/features/settings/presentation/settings_screen.dart` — add one
  "Flash on ring" `TkSegmented<bool>` under "Speak title on ring".
- `android/app/src/main/kotlin/com/metsz007/takna/MainActivity.kt` — add a
  `setTorch` case (guarded, best-effort, no permission); force torch off in the
  existing `stopAlarm` and `onDestroy` for safety.
- `test/alarm_flash_test.dart` — **new**; copies the `alarm_speak_test.dart`
  harness, recording `takna/settings` calls to assert the blink.

No repository, scheduler, notification-service, DB, router, or manifest change.

## Steps

1. **State fields (`alarm_screen.dart`).** Next to `_notes` (line 36), add:
   ```dart
   // Flash-on-ring (accessibility): pulse the screen + camera torch while
   // ringing. Loaded from prefs; _flashOn ping-pongs the current phase.
   bool _flashOn = false;
   Timer? _flashTimer;
   ```

2. **Read the pref + start the pulse in the existing presets read.** In the
   ungated `SharedPreferences.getInstance().then` block (lines 95-100), after the
   presets `setState`, start the timer when enabled:
   ```dart
   if (prefs.getBool('flashOnRing') ?? false) {
     // ~0.7Hz: a calm pulse, well under the 3Hz photosensitivity ceiling.
     _flashTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
       if (!mounted) return;
       setState(() => _flashOn = !_flashOn);
       // Best-effort torch on the same beat; native swallows "no flash unit".
       _native.invokeMethod('setTorch', {'on': _flashOn});
     });
   }
   ```
   // ponytail: 700ms is THE calibration knob for this feature — the pulse
   // period. Its floor is set by accessibility, not taste: WCAG limits flashing
   // to <3 per second (photosensitive-seizure safety), so never drop this below
   // ~350ms. Slower = calmer; faster = more attention but riskier. One timer,
   // one bool, drives screen + torch together — no second clock to keep aligned.

3. **Wrap the body in a flash overlay (`build`).** The body is currently
   `SafeArea(child: LayoutBuilder(...))` (lines 162-346). Wrap it so a single
   translucent amber layer sits *above* the content — a wash, not a repaint, so
   the light title/buttons stay legible through it:
   ```dart
   body: Stack(children: [
     SafeArea(child: LayoutBuilder(/* ...unchanged... */)),
     if (_flashTimer != null)
       Positioned.fill(
         child: IgnorePointer(
           child: AnimatedOpacity(
             opacity: _flashOn ? 0.5 : 0.0,
             duration: const Duration(milliseconds: 320),
             child: const ColoredBox(color: Color(0x80E0A43B)),
           ),
         ),
       ),
   ]),
   ```
   // ponytail: overlay, not a background swap. Flashing the whole surface bright
   // would wash out the light-colored title/buttons every half-second (an
   // accessibility own-goal — unreadable at the peak). A ≤50% amber wash *over*
   // the content keeps text readable while the *change* is what grabs the eye.
   // `IgnorePointer` so it never eats a Snooze/Dismiss tap. Gated on
   // `_flashTimer != null` so when the feature is off there is literally no
   // extra widget — identical tree to today.

4. **Stop the pulse + force torch off in `dispose`.** In `dispose` (lines
   103-111), next to the existing `_native.invokeMethod('stopAlarm')`:
   ```dart
   _flashTimer?.cancel();
   _native.invokeMethod('setTorch', {'on': false}); // never leave the LED lit
   ```
   // ponytail: dispose always runs on Snooze/Dismiss/back, and it already calls
   // stopAlarm — one more channel call here guarantees the torch is off. A
   // stuck-on torch is the one real bug in this feature (heat + battery), so it
   // gets an explicit off here AND a belt-and-suspenders off natively (step 6).
   // If the OS kills the process mid-ring the camera resource is released by the
   // system anyway, so process death needs no handling.

5. **Native `setTorch` (`MainActivity.kt`).** Add a case to the `when (call.method)`
   block (alongside `playAlarm`/`stopAlarm`), and the imports it needs:
   ```kotlin
   "setTorch" -> {
       // Blink the flashlight. setTorchMode is API 23+ and needs NO permission.
       // Best-effort: no flash unit / torch busy / older OS → silently ignore;
       // the alarm sound and screen pulse are unaffected.
       if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
           val on = call.argument<Boolean>("on") ?: false
           try {
               val cm = getSystemService(Context.CAMERA_SERVICE) as CameraManager
               val id = cm.cameraIdList.firstOrNull {
                   cm.getCameraCharacteristics(it)
                       .get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
               }
               if (id != null) cm.setTorchMode(id, on)
           } catch (e: Exception) { /* torch unavailable — ignore */ }
       }
       result.success(null)
   }
   ```
   Imports to add: `android.content.Context`,
   `android.hardware.camera2.CameraManager`,
   `android.hardware.camera2.CameraCharacteristics`.
   // ponytail: `firstOrNull { FLASH_INFO_AVAILABLE }` picks whichever lens has an
   // LED (usually the back) instead of assuming id "0". Recomputing the id each
   // call is fine at ~1.4 calls/sec; caching it would be premature.

6. **Force torch off natively too (`MainActivity.kt`).** In the existing
   `stopAlarm` case (lines 77-82) and `onDestroy` (88-92), turn the torch off so
   an alarm that ends by any native path also kills the LED. Factor a tiny
   `torchOff()` helper that runs the step-5 body with `on = false` and call it in
   both places.
   // ponytail: reuses step 5's guarded try/catch — same ceiling, same swallow.

7. **Settings toggle (`settings_screen.dart`).** Directly after the
   "Speak title on ring" `TkSegmented` (ends line 174), inside the same Defaults
   `TkCard` `Column`, add a divider + the toggle, copied verbatim with the key
   swapped:
   ```dart
   Container(height: 1, color: t.line,
       margin: const EdgeInsets.symmetric(vertical: 16)),
   Text('Flash on ring', style: body(13.5, FontWeight.w600, t.ink)),
   const SizedBox(height: 10),
   TkSegmented<bool>(
     options: const [false, true],
     value: prefs.getBool('flashOnRing') ?? false,
     labelOf: (v) => v ? 'On' : 'Off',
     onChanged: (v) async {
       await prefs.setBool('flashOnRing', v);
       setState(() {});
     },
   ),
   ```

## Done when

- `test/alarm_flash_test.dart` (new) passes. It copies the `alarm_speak_test.dart`
  harness — `_FakeRepo`/`_FakeNotificationService`, the `GoRouter` with a `/`
  and an `/alarm` route, `SharedPreferences.setMockInitialValues`, and a `_pump`
  that `pumpWidget`s then `pump()`s once so the prefs read resolves — but the
  `takna/settings` mock **records** every `MethodCall` (as
  `alarm_challenge_test.dart:70-76` shows) so `setTorch` calls can be asserted.
  Cases:
  - **Enabled → screen pulses:** `flashOnRing: true`; after
    `tester.pump(Duration(milliseconds: 700))` the amber overlay's
    `AnimatedOpacity.opacity` is `0.5` (find the `AnimatedOpacity` and read its
    widget); after another 700ms it's back to `0.0`. (An `AnimatedOpacity` widget
    is present in the tree only when enabled — assert `findsOneWidget`.)
  - **Enabled → torch blinks on the same beat:** after advancing ~1.5s, the
    recorded calls include `setTorch` with `{'on': true}` and with `{'on': false}`.
  - **Disabled → nothing flashes:** `flashOnRing: false` (or unset) → no
    `AnimatedOpacity` in the tree (`findsNothing`) and **zero** `setTorch` calls,
    and the screen still shows `'Take meds'` and the `'Dismiss'` control (fail-safe:
    identical to today's ring screen).
  - **Dismiss turns the torch off + stops the pulse:** with `flashOnRing: true`,
    advance one beat, tap `'Dismiss'`, `pumpAndSettle` → the recorded calls end
    with a `setTorch {'on': false}` and no `setTorch` arrives after unmount
    (the timer is cancelled).
- `flutter analyze` clean.
- Existing alarm-screen suites still green — `test/alarm_speak_test.dart`,
  `test/alarm_challenge_test.dart`, `test/alarm_snooze_test.dart`,
  `test/alarm_notes_test.dart`, `test/alarm_dismiss_test.dart` (they set
  `flashOnRing` unset/false, so no overlay and no `setTorch` — their trees and
  channel expectations are unchanged; the `takna/settings` mock still returns
  `null` for `playAlarm`/`stopAlarm`).
- [ ] Manual (device with a flashlight): Settings → turn **Flash on ring** on.
  Let an alarm ring full-screen → the screen pulses amber ~once a second **and**
  the back flashlight blinks on the same beat, while the title/buttons stay
  readable through the wash. Snooze and Dismiss still tap through the overlay.
  Dismiss → the flashlight goes off and stays off. Ring a second alarm with the
  setting **off** → no pulse, no torch, screen identical to before.
- [ ] Manual (device with **no** flashlight, or torch guard on API < 23): ring
  with the setting on → the screen still pulses, no crash, alarm sound unaffected
  (the native `setTorch` no-ops).

## Out of scope

- **Per-reminder flash** — one global toggle only (the task scope), matching the
  `speakTitle` model. A per-reminder column can be added later if asked.
- **Configurable flash color, brightness, or rate** — fixed amber wash at ~0.7Hz;
  the 700ms period is a code-level calibration knob, not a user setting. YAGNI.
- **A native torch blink loop / camera plugin** — torch is a stateless
  `setTorch(on)` one-shot driven by the Dart timer; no `torch`/`camera` package
  is added (`setTorchMode` covers it with no permission).
- **Vibration or haptic pulse on ring** — a separate accessibility signal; not
  this plan. (The alarm channel's own vibration is unchanged.)
- **iOS** — Android-only per project scope; the native piece is Kotlin-only and
  the Dart `setTorch` invoke simply no-ops on a platform without the handler.
- **Any schema/DB, dependency, permission, scheduler, or notification change** —
  the pref is a single `shared_preferences` bool; the torch needs no permission.
