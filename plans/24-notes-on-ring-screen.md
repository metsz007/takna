---
status: in-progress
verified-by:
  - test/alarm_notes_test.dart
---

# Plan 24 — Notes on the ring screen

**Outcome:** The full-screen alarm ring UI shows the reminder's `notes` under
the title when they exist, so the moment of action (e.g. a med dosage) is on
screen — the one surface that was still missing it. Notes already show in the
scheduled notification body (`scheduler.dart:133`) and on the detail screen
(`reminder_detail_screen.dart:194-205`). Display-only, clamped and muted; a
reminder with no notes (or a row that can't be resolved) looks exactly like
today's title-only screen — no gap, no label.

## Prereq

None new. Plan 05 (the ring screen), plan 13 (made the ring body scrollable so
controls stay reachable), plan 20-ish challenge lookup (the single `getById`
read this reuses), and plan 22 (snooze presets in state) are all done. No
schema/DB change (`notes` has existed since v1), no new dependency, no
scheduler/notification change.

## What already exists (traced)

- **The single read path — reuse it, don't add a second.**
  `alarm_screen.dart:65-68` already does exactly one repository read in
  `initState`:
  ```dart
  ref.read(reminderRepositoryProvider).getById(p.reminderId).then((r) {
    _native.invokeMethod('playAlarm', {'sound': r?.soundKey});
    if (mounted) setState(() => _challenge = r?.challenge);
  });
  ```
  This fetch already resolves `soundKey` and `challenge` off the same
  `Reminder` row. `notes` is another column on that same row — this plan reads
  `r?.notes` inside this **existing** `.then`, adding no new read, respecting
  CLAUDE.md's one-directional flow (UI reads state via provider/repository).
  `getById` returns `Future<Reminder?>` (`reminder_repository.dart:15`); the
  `Reminder` drift row carries `notes` (nullable text, `database.dart:9`).
- **The fail-safe is already the screen's idiom.** A deleted/missing row →
  `r` is null → `soundKey`/`challenge` fall to null today (comment at
  `alarm_screen.dart:62-64`, "fail open"). `notes` follows the same rule: null
  row → `_notes` stays null → nothing renders. And `_notes` starts null, so the
  microtask window before `getById` resolves shows the title-only screen — the
  same fail-safe idiom as `_challenge` and `_presets`.
- **The title to sit under.** `alarm_screen.dart:176-178` — the centered
  `Text(p.title, …)` from the payload, followed by `SizedBox(height: 18)` then
  the big clock Row. The notes block goes between the title and that `SizedBox`.
- **The muted styling to match.** The ring screen is a fixed dark surface with
  its own local palette (`heroInk = 0xFFF2EBDA`, `heroSub = 0xB3F2EBDA`,
  `amber`, defined in `build` at lines 143-145) — it is deliberately *not*
  theme-token driven (it renders over the lock screen in one fixed look).
  `heroSub` is the existing muted-on-dark token used for the "PM" and hint text;
  notes reuse it. The detail screen's `'NOTES'` label + `body(14, w400)` block
  (`reminder_detail_screen.dart:200-202`) is the sibling surface, but the ring
  screen wants the text alone, no label — the label would compete with the big
  amber `REMINDER` eyebrow already above the title.

## Context (files this touches)

- `lib/features/reminders/presentation/screens/alarm_screen.dart` — add a
  `String? _notes` state field; set it in the existing `getById(...).then`;
  render a clamped muted `Text` under the title only when non-empty.
- `test/alarm_notes_test.dart` — **new**; copies the `alarm_challenge_test.dart`
  harness verbatim (that test already overrides `getById` to return a
  fabricated `Reminder`), swapping `challenge:` for `notes:`.

No repository, scheduler, notification-service, detail-screen, settings, DB, or
router change.

## Steps

1. **State field (`alarm_screen.dart`).** Next to `_challenge` (line 33), add:
   ```dart
   // The reminder's notes, resolved from the same getById as soundKey/challenge.
   // null = none or not-yet/unresolved → nothing renders (title-only screen).
   String? _notes;
   ```

2. **Set it in the existing read (no new fetch).** In the `getById(...).then`
   block at lines 65-68, fold `notes` into the same `setState`:
   ```dart
   if (mounted) setState(() {
     _challenge = r?.challenge;
     _notes = r?.notes;
   });
   ```
   // ponytail: same row, same await, same setState — reading `r?.notes` here is
   // free. A second getById would be a redundant read and would violate the
   // "one read path" instruction.

3. **Render under the title.** Between the title `Text` (ends line 178) and the
   `SizedBox(height: 18)` (line 179), insert a conditional block that renders
   nothing when notes are null/blank:
   ```dart
   if (_notes != null && _notes!.trim().isNotEmpty) ...[
     const SizedBox(height: 14),
     Text(_notes!.trim(),
         textAlign: TextAlign.center,
         maxLines: 4,
         overflow: TextOverflow.ellipsis,
         style: body(15, FontWeight.w400, heroSub, height: 1.4)),
   ],
   ```
   The `...[ ]` spread means an empty/absent note contributes **no widget and no
   gap** — the title flows straight into the clock exactly as today. `maxLines:
   4` + `ellipsis` clamps a long note so the dismiss/snooze controls below stay
   anchored; the surrounding `SingleChildScrollView` (plan 13) still lets a user
   scroll if a device is very short. `heroSub` is the muted token; `w400`
   (regular) reads as secondary against the `w800` title.
   // ponytail: no 'NOTES' label — the amber `REMINDER` eyebrow already frames
   // this column; a second label is noise. Text-only, like the notification
   // body. maxLines 4 is a display clamp, not truncation of stored data — the
   // detail screen still shows the note in full.

## Done when

- `test/alarm_notes_test.dart` (new) passes. It copies the
  `alarm_challenge_test.dart` harness — `_FakeRepo extends ReminderRepository`
  overriding `getById` to return a fabricated `Reminder(...)`, `_FakeScheduler`,
  `_FakeNotificationService`, the `takna/settings` MethodChannel stub, and the
  `_pump` that flushes the 2s re-cancel timer then `pump()`s once so `getById`
  resolves — swapping the `challenge:` parameter for a `notes:` one. Payload
  stays `'0|5|rid|Take pills'`. Cases:
  - **Notes render under the title:** `notes: 'Two tablets with water'` → after
    the pump, `find.text('Two tablets with water')` is `findsOneWidget`.
  - **Null notes render nothing:** `notes: null` → `find.textContaining('tablets')`
    is `findsNothing`, and the screen still shows `'Take pills'` and the
    `'Dismiss'` / `'Snooze 5 min'` controls (fail-safe: title-only screen).
  - **Blank/whitespace notes render nothing:** `notes: '   '` → no notes widget
    beyond the title/eyebrow (guards the `.trim().isNotEmpty` check).
  - **Controls stay reachable with a long note:** `notes:` a ~400-char string →
    `find.text('Snooze 5 min')` and `find.text('Dismiss')` are each
    `findsOneWidget` and tapping `'Snooze 5 min'` records `snooze('rid', 5)`
    (the clamp + scrollable body keep the buttons anchored, not pushed off).
- `flutter analyze` clean.
- Existing alarm-screen suites still green — `test/alarm_challenge_test.dart`,
  `test/alarm_snooze_test.dart`, `test/alarm_speak_test.dart`,
  `test/alarm_dismiss_test.dart` (the notes block is additive; those fakes'
  `getById` returns `notes: null` or an empty db, so their screens are
  unchanged).
- [ ] Manual (device/emulator): create an alarm reminder with a note (e.g.
  "Two tablets with water"), let it ring full-screen → the note shows muted
  under the title, above the clock → snooze/dismiss still reachable. Create a
  second reminder with **no** note → its ring screen looks exactly as before
  (no empty gap where notes would be). Add a very long note → it clamps to ~4
  lines with an ellipsis and the buttons stay on screen.

## Out of scope

- **A 'NOTES' label / card chrome** on the ring screen — text-only under the
  title (the detail screen keeps its labelled card).
- **Making the note scroll/expand independently, tap-to-expand, or "show more"**
  — a static 4-line clamp; the whole body already scrolls (plan 13) if needed.
- **A second read path / re-reading notes** — reuses the one existing `getById`.
- **Speaking the notes via TTS** — plan 14 speaks the title only; unchanged.
- **Any schema/DB change, new dependency, or scheduler/notification change** —
  `notes` already exists and already rides the notification body.
