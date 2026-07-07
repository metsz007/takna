---
status: in-progress
verified-by:
  - test/reminder_vibration_test.dart
---

# Plan 34 — Per-reminder vibration pattern

**Outcome:** Each reminder can carry its own vibration pattern (a small
bundled set — Default / Gentle / Strong / None) exactly the way it already
carries a per-reminder alarm sound (plan 11). The pattern the user picks is the
buzz the phone makes while the full-screen alarm rings. A `vibeKey` nullable
column, a `TkSegmented` picker sitting right under the "Alarm sound" card, and
one more argument on the already-existing native `playAlarm` call. Existing
reminders keep `vibeKey == null` → the standard alarm buzz (see the honesty note
in *Where the vibration actually happens*).

## Prereq

None new. Plan 11 (per-reminder sound) is done and is the sibling this copies
almost line-for-line: the same nullable-key column shape, the same
`sounds.dart` catalog+resolver seam, the same "resolve on the same `getById`
and hand it to native `playAlarm`" wiring in `alarm_screen.dart`, the same
`TkSegmented<String?>` picker in add/edit. No new dependency (Android's
`Vibrator`/`VibrationEffect` is platform, not a package). Android-only —
per `MEMORY.md` iOS is deferred (see Out of scope).

## Where the vibration actually happens (traced — read this before scoping)

The task asked to be honest about *which layer* the pattern applies at. On
Android a notification **channel's** vibration is baked at channel creation and
immutable on API 26+ (`notification_service.dart:175-183` creates
`takna_alarms` once at `init()`), so N patterns would mean N channels — the
same balloon plan 11 refused for sound. It is not needed here for the same
reason: **the ringing alarm does not vibrate via the channel — it vibrates via
the app's own native `playAlarm` path**, where a plain `Vibrator` service call
takes any pattern with zero channels.

- **Alarm mode (`isAlarm == true`, the default/core):** the notification's
  `fullScreenIntent` (`notification_service.dart:26`) launches `AlarmScreen`,
  whose `initState` immediately `cancel`s the notification
  (`alarm_screen.dart:56,62`) — which also silences the channel's own insistent
  vibration (`FLAG_INSISTENT`, `notification_service.dart:27`) after a brief
  pre-roll. From then on the ring is driven entirely by the native
  `playAlarm` MethodChannel (`alarm_screen.dart:69` → `MainActivity.kt:42-76`),
  which today loops a `Ringtone` and ramps its volume but **does not vibrate at
  all**. So per-reminder vibration on Android = **start a `Vibrator` waveform
  inside `playAlarm`, keyed by `vibeKey`, and cancel it in `stopAlarm`** —
  exactly parallel to how `soundKey` already rides `playAlarm`
  (`MainActivity.kt:47-53`). Zero extra channels.
- **Notification mode (`isAlarm == false`):** no `AlarmScreen`, no native
  player — vibration is purely the `takna_notifications` channel's own
  (`notification_service.dart:33-41`). A per-reminder pattern here would need
  channel-per-pattern (the immutable-channel constraint). This is the exact
  same non-core gap plan 11 deferred for sound; it is deferred here too, with
  the same `ponytail:` upgrade path. Costs nothing to the alarm promise.

Honest scope table (mirrors plan 11's):

| | Android alarm mode (core) | Android notification mode |
|---|---|---|
| **Per-reminder vibration** | ✅ native `Vibrator` in `playAlarm(vibe)` | ❌ keeps `takna_notifications` channel default (deferred) |

### The one behavior change, called out

Today the sustained ring has **no** vibration (only the ~sub-second channel
pre-roll before `AlarmScreen` cancels the notification). This plan makes
`vibeKey == null` ("Default") map to a **standard repeating buzz** in native
code, so every existing alarm reminder gains a sustained vibration on the ring
screen. That is a deliberate improvement — an alarm that buzzes is what users
expect — and **"None" is the explicit opt-out** for anyone who wants silence-
of-touch. This is the honest tradeoff, not a silent one; it is the only
behavior delta and it is guarded by the "None" choice. (If preserving today's
no-buzz default is ever preferred over the desirable default, flip null → the
empty pattern in `MainActivity.kt`'s `when` — a one-line change, noted there.)

## What already exists (traced)

- **The nullable-key column pattern.** `database.dart:35` is `soundKey`
  (`text().nullable()`), migrated at `database.dart:111`
  (`if (from < 9) addColumn(reminders, reminders.soundKey)`), `schemaVersion` is
  **14** (`database.dart:99`), last migration `if (from < 14)` at line 119.
  `vibeKey` is the identical shape one migration step later.
- **The one read path on the ring screen — reuse it.** `alarm_screen.dart:68-79`
  already does exactly one `getById` in `initState` and folds `soundKey`,
  `challenge`, and `notes` off that one `Reminder` row:
  ```dart
  ref.read(reminderRepositoryProvider).getById(p.reminderId).then((r) {
    _native.invokeMethod('playAlarm', {'sound': r?.soundKey});
    if (mounted) setState(() { _challenge = r?.challenge; _notes = r?.notes; });
  });
  ```
  `vibeKey` is another column on that same row → add `'vibe': r?.vibeKey` to the
  **existing** `playAlarm` invoke. No new read, no payload-format change,
  respects CLAUDE.md's one-directional flow. Deleted/missing row → `r` null →
  `vibe` null → the Default pattern (fail-safe, same idiom as `sound`).
- **The native `playAlarm`/`stopAlarm` handler.** `MainActivity.kt:42-82` — the
  `playAlarm` branch already reads `call.argument<String>("sound")` and holds
  the loop/ramp state; `stopAlarm` (line 77) and `onDestroy` (line 88) already
  tear the ringtone down. The vibrator is a second field torn down in the same
  two places. The volume-ramp constants (`RAMP_*`, `MainActivity.kt:21-24`) are
  the existing "calibration knob" precedent — the vibration pattern arrays are
  the vibration equivalent and get the same `ponytail:` knob comment.
- **The catalog+resolver seam.** `lib/core/notifications/sounds.dart` is the
  template: a `const` catalog of `(key, label, …)` records plus a pure
  `soundLabelFor(String? key)` that returns `'Default'` for null/unknown and
  never throws (`sounds.dart:24-29`). `vibrations.dart` is the same file with
  `label` only (no `iosFile` — Android-only).
- **The picker.** `add_edit_reminder_screen.dart:611-626` is the "Alarm sound"
  `TkCard` + `TkSegmented<String?>` over `[null, 'chime', 'classic', 'buzzer']`
  with `labelOf: soundLabelFor`. The vibration card is a verbatim copy under it.
  `_soundKey` is declared (line 52), initialized from `r.soundKey` (line 144),
  and written into the `Reminder(...)` at line 201 — `_vibeKey` shadows all
  three. `TkSegmented` handles nullable `T` and renders `labelOf` for each
  option (`widgets.dart:6-38`).
- **VIBRATE permission is NOT declared.** `AndroidManifest.xml:2-7` lists
  POST_NOTIFICATIONS, USE_FULL_SCREEN_INTENT, SCHEDULE_EXACT_ALARM,
  RECEIVE_BOOT_COMPLETED, WAKE_LOCK, REQUEST_IGNORE_BATTERY_OPTIMIZATIONS — no
  `VIBRATE`. Calling `Vibrator` without it silently no-ops, so this plan **must**
  add the permission (step 1). It's a normal (non-runtime) permission — declare
  only, no prompt.

## Context (files this touches)

- `android/app/src/main/AndroidManifest.xml` — add
  `<uses-permission android:name="android.permission.VIBRATE"/>`.
- `lib/core/notifications/vibrations.dart` — **new**, the pure seam: catalog +
  `vibeLabelFor` (mirrors `sounds.dart`, minus `iosFile`).
- `lib/core/database/database.dart` — add `vibeKey` column; bump
  `schemaVersion` 14→15; `onUpgrade` `if (from < 15) addColumn(...)`.
- `lib/core/database/database.g.dart` — regenerated (`dart run build_runner`).
- `android/app/src/main/kotlin/com/metsz007/takna/MainActivity.kt` — `playAlarm`
  reads an optional `vibe` arg, resolves it to a `LongArray` pattern, and starts
  a repeating `Vibrator` waveform; `stopAlarm` + `onDestroy` cancel it.
- `lib/features/reminders/presentation/screens/alarm_screen.dart` — add
  `'vibe': r?.vibeKey` to the existing `playAlarm` invoke (no new read).
- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  a `_vibeKey` field + a "Vibration" `TkCard` under the "Alarm sound" card.
- `test/reminder_vibration_test.dart` — **new**; copies
  `test/reminder_sound_test.dart` structure.

No scheduler, no `notification_service.dart`, no repository change — Android
vibration never rides the notification/schedule path (that's the whole point of
*Where the vibration actually happens*). Smaller than plan 11, which had to
thread `soundKey` through `schedule()` for iOS.

## Steps

1. **Permission (`AndroidManifest.xml`).** Add next to the others (line 2-7):
   ```xml
   <uses-permission android:name="android.permission.VIBRATE"/>
   ```
   // ponytail: normal permission, declare-only — no runtime request, no
   // onboarding step. Without it `Vibrator` no-ops silently.

2. **Catalog + resolver — `lib/core/notifications/vibrations.dart`** (copy of
   `sounds.dart`, label-only; the actual `long[]` patterns live in Kotlin where
   `Vibrator` needs them):
   ```dart
   /// Per-reminder vibration patterns. One shared catalog for the picker; the
   /// actual timing arrays live in MainActivity.kt (native, where Vibrator is).
   /// key == null is "Default" (a standard repeating buzz) and is not listed.
   const vibeCatalog = <({String key, String label})>[
     (key: 'gentle', label: 'Gentle'),
     (key: 'strong', label: 'Strong'),
     (key: 'none', label: 'None'),
   ];

   /// UI label for [key]; "Default" for null or any unknown key. Pure, never
   /// throws — the trust boundary for a stale/hand-edited vibeKey.
   String vibeLabelFor(String? key) {
     for (final v in vibeCatalog) {
       if (v.key == key) return v.label;
     }
     return 'Default';
   }
   ```
   // ponytail: no `iosFile` field — Android-only (MEMORY.md). iOS vibration is
   // a different mechanism (critical-alert / UNNotificationSound); add the
   // field only when iOS is on the table.

3. **Column + migration (`database.dart`).** After `soundKey` (line 35) add:
   ```dart
   // null = Default (standard repeating buzz); 'gentle'/'strong'/'none' name a
   // vibrations.dart catalog entry. Ring-screen-only — the scheduler and the
   // notification path ignore it (vibration rides native playAlarm, not the
   // channel). Never derived.
   TextColumn get vibeKey => text().nullable()();
   ```
   Bump `schemaVersion` to **15** (line 99) and add to `onUpgrade` after the
   `from < 14` line:
   ```dart
   if (from < 15) await m.addColumn(reminders, reminders.vibeKey);
   ```
   Regenerate `database.g.dart`. Plan 03's backup rides the generated
   `toJson`/`fromJson`, so `vibeKey` round-trips for free — nothing to change.

4. **Native vibrate (`MainActivity.kt`).** Add a `Vibrator` field beside
   `ringtone` (line 27) and, in the `playAlarm` branch (after the ringtone is
   started, ~line 61, before `result.success`), resolve `vibe` → pattern and
   start a repeating waveform:
   ```kotlin
   // ponytail: THE vibration calibration knob — timings in ms, [wait, buzz,
   // wait, buzz, …]. null/'default'/unknown → the standard buzz. Tune these
   // arrays, nothing else. 'none' → empty array → no vibration (the opt-out).
   // To restore the pre-plan-34 no-buzz default, make the null branch emptyPattern.
   val vibe = call.argument<String>("vibe")
   val pattern = when (vibe) {
       "none"   -> longArrayOf()
       "gentle" -> longArrayOf(0, 250, 900)
       "strong" -> longArrayOf(0, 700, 300)
       else     -> longArrayOf(0, 500, 500)   // null/default/unknown
   }
   vibrator?.cancel()
   if (pattern.isNotEmpty()) {
       vibrator = getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
       if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
           vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0)) // repeat at index 0
       } else {
           @Suppress("DEPRECATION") vibrator?.vibrate(pattern, 0)
       }
   }
   ```
   In `stopAlarm` (line 77-82) and `onDestroy` (line 88-92) add
   `vibrator?.cancel()` next to the existing `ringtone?.stop()`.
   // ponytail: plain `VIBRATOR_SERVICE`, not the API-31 `VibratorManager`. The
   // deprecated getter still works on all supported levels; upgrade to
   // VibratorManager only if a lint/target-SDK bump forces it. Ceiling: one
   // deprecation warning, behavior identical.

5. **Ring screen passes the key (`alarm_screen.dart`).** In the existing
   `getById(...).then` (line 68-69), add `'vibe'` to the same `playAlarm` map:
   ```dart
   _native.invokeMethod('playAlarm', {'sound': r?.soundKey, 'vibe': r?.vibeKey});
   ```
   // ponytail: same row, same await, same invoke — free. `stopAlarm` already
   // fires in `dispose` (line 105) and now also cancels the vibrator natively;
   // nothing to add on the Dart side.

6. **Add/Edit picker (`add_edit_reminder_screen.dart`).** Declare `_vibeKey`
   beside `_soundKey` (line 52); init it from `r.vibeKey` beside line 144; set
   `vibeKey: _vibeKey` in the `Reminder(...)` beside line 201. Then copy the
   "Alarm sound" `TkCard` (lines 610-626) directly below itself:
   ```dart
   const SizedBox(height: 11),
   TkCard(
     child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
       Row(children: [
         Icon(Icons.vibration, size: 20, color: t.ic1),
         const SizedBox(width: 13),
         Text('Vibration', style: body(14, FontWeight.w600, t.ink)),
       ]),
       const SizedBox(height: 12),
       TkSegmented<String?>(
         options: const [null, 'gentle', 'strong', 'none'],
         value: _vibeKey,
         labelOf: vibeLabelFor,
         onChanged: (v) => setState(() => _vibeKey = v),
       ),
     ]),
   ),
   ```
   // ponytail: shown for both alert styles (unlike the dismiss-challenge card,
   // which is `if (_isAlarm)`-gated). Notification mode ignores vibeKey today
   // (Out of scope), but hiding the control would just confuse — the setting is
   // harmless and forward-compatible when notification-mode vibration lands.

## Done when

- `test/reminder_vibration_test.dart` (new) passes — pure, no platform channels;
  copies `test/reminder_sound_test.dart`:
  - **Catalog integrity:** every `vibeCatalog` entry has a non-empty `key` and
    `label`; keys are unique.
  - **Resolver, known key:** `vibeLabelFor('gentle')` returns its catalog label.
  - **Resolver, default + unknown:** `vibeLabelFor(null)` and
    `vibeLabelFor('bogus')` both return `'Default'` — never throws (the stale-key
    trust boundary).
  - **Migration/column:** a `RemindersCompanion.insert` without `vibeKey` reads
    back `null` (default preserved); a round-tripped `vibeKey: Value('strong')`
    reads back `'strong'` (in-memory `AppDatabase.forTesting`, exactly like the
    `soundKey column` group in `reminder_sound_test.dart:46-71`).
- `flutter analyze` clean; all existing suites still green (the alarm-screen
  fakes' `getById` returns `vibeKey: null` or an empty db → the extra map key is
  inert; `MainActivity.kt` is native so unit tests don't touch it).
- [ ] Manual (Android device/emulator): create an alarm-mode reminder with
  **Strong** → when it rings full-screen, the phone buzzes the strong pattern
  and keeps buzzing until Snooze/Dismiss, then stops immediately.
- [ ] Manual (Android): a reminder left on **Default** buzzes the standard
  pattern on the ring screen (the deliberate behavior add); one set to **None**
  rings sound but does **not** vibrate.
- [ ] Manual (Android): **Gentle** is perceptibly softer/less frequent than
  **Strong** (the calibration knob reads right); tune the arrays in
  `MainActivity.kt` if a device's motor makes them indistinguishable.
- [ ] Manual (Android): reboot with a scheduled custom-vibration alarm pending →
  it still fires and buzzes the chosen pattern (reboot survival unaffected —
  `vibeKey` is read from the DB at ring time, not baked into the queue).

## Out of scope

- **Android notification-mode vibration.** Stays the single
  `takna_notifications` channel default. // ponytail: per-pattern here needs
  channel-per-pattern (immutable channel vibration on API 26+, the same
  constraint plan 11 hit for sound); upgrade path is one channel per catalog
  entry created at `init()`, picked by `vibeKey` in `schedule()`. Not worth it
  for the non-core mode.
- **iOS vibration.** Android-only per MEMORY.md; iOS haptics/critical-alert are
  a separate mechanism and a separate plan. `vibeCatalog` has no `iosFile` field
  precisely so this stays out.
- **Amplitude / intensity control, custom user-drawn patterns, per-occurrence
  variation.** Fixed bundled set of four (Default/Gentle/Strong/None), one per
  reminder — mirrors the fixed sound catalog.
- **A separate VIBRATE runtime-permission flow or onboarding step.** It's a
  normal (declare-only) permission; no prompt, no reliability-panel row.
- **Vibrating the brief channel pre-roll per-reminder.** The `takna_alarms`
  channel's own insistent buzz (before `AlarmScreen` cancels the notification)
  stays shared/default — only the sustained native ring is per-reminder.
