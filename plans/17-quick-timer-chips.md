---
status: in-progress
verified-by:
  - test/quick_timer_test.dart
---

# Plan 17 — Quick timer chips on the home screen

**Outcome:** A small row of tap-to-set timer chips (10 / 20 / 60 min) on the
home screen creates a one-shot reminder that fires in exactly that many minutes
— a plain normal reminder, so it shows in Today, can become the hero, and gets
edit/detail/delete/history for free — with zero new dependency, DB, model, or
scheduler change.

## Prereq

None. A quick timer is a one-time `Reminder` (`rruleString == null`) built the
same way `_save`'s create branch already builds one, then handed to the
existing `ReminderRepository.save` (upsert → `reconcile()`). No natural-language
parsing — buttons only (NL was explicitly rejected in an earlier audit).

## Design decisions

- **A quick timer is just a normal one-shot reminder.** `startDateTime =
  now + N min`, `rruleString = null`, `offsetMinutes = 0`, `isEnabled = true`.
  Everything downstream (hero, Today section, detail, edit, delete, alarm
  history, reboot survival) works with no extra code because it routes through
  the exact same `save` path as the add screen. // ponytail: no "timer" type, no
  new column, no new repo method — it's a reminder that happens to fire soon.
- **`offsetMinutes = 0`, always.** A quick timer must fire *at* now+N, so a
  lead-time offset makes no sense here — we hardcode 0 and never read
  `defaultOffset` (that pref is a lead-time, wrong semantics for a countdown).
- **Alert style inherits the app create default (`isAlarm: true`).** There is no
  persisted "default alert style" pref — settings stores only `defaultOffset`
  and `defaultSnooze` (confirmed in `settings_screen.dart`), and both the DB
  column (`isAlarm` withDefault true) and the add screen (`_isAlarm = true`)
  default to Alarm. So a quick timer is an Alarm. If a per-reminder tweak is
  wanted, the user opens the created reminder and edits it — that already works.
  // ponytail: no new setting; inherit the one default that exists.
- **Snooze inherits `defaultSnooze`** (the one relevant pref the add screen
  reads), falling back to 5. One `SharedPreferences` read, same as `_load`.
- **Title = `"$minutes min timer"`** (e.g. "20 min timer") — distinguishable in
  the list when several are set, and free. // ponytail: no "(1)" munging, no
  uniqueness check; duplicate titles are fine.
- **Durations are a const list** `const [10, 20, 60]` — edit the list to change
  the chips; not user-configurable (YAGNI until asked).
- **One chip widget, reused in both list and empty state.** The most likely
  moment to want a quick timer is a fresh install with no reminders, so the row
  must also appear in `_EmptyState`, not only `_HomeList`.

## Context (files this touches)

- `lib/features/reminders/presentation/screens/home_screen.dart` — the whole
  feature lives here:
  - a top-level pure `quickTimerReminder(int minutes, {int snoozeMinutes, DateTime? now})`
    that returns the built `Reminder` (mirrors the existing top-level
    `distinctTags` helper in this file — a public, testable seam, no widget
    needed to exercise the construction logic);
  - a `_QuickTimers` `ConsumerWidget` (the chip row) that on tap builds the
    reminder and calls `ref.read(reminderRepositoryProvider).save(...)`;
  - render `_QuickTimers` once in `_HomeList` (under `_Header`, before the tag
    chips / hero) and once in `_EmptyState` (below the "Add a reminder" button).
- `test/quick_timer_test.dart` — **new** (sits alongside `add_edit_test.dart`,
  `recurrence_test.dart`).

Not touched: repository, scheduler, DB schema, model, router, notifications,
providers, settings.

## Steps

1. **Pure builder — top-level in `home_screen.dart`.** Add, next to
   `distinctTags` / `_countdown`:
   ```dart
   /// A quick timer is a one-shot reminder that fires in [minutes] minutes.
   /// Built exactly like the add screen's create branch (offset 0 — fire at the
   /// target, not before; Alarm style — the app-wide create default).
   Reminder quickTimerReminder(int minutes,
       {int snoozeMinutes = 5, DateTime? now}) {
     final n = now ?? DateTime.now();
     return Reminder(
       id: const Uuid().v4(),
       title: '$minutes min timer',
       notes: null,
       startDateTime: n.add(Duration(minutes: minutes)),
       timeZone: tz.local.name,
       rruleString: null,
       offsetMinutes: 0,
       snoozeMinutes: snoozeMinutes,
       isEnabled: true,
       isAlarm: true,
       challenge: null,
       soundKey: null,
       nagMinutes: 0,
       tag: null,
       createdAt: n,
       updatedAt: n,
     );
   }
   ```
   Add the imports this pulls in: `package:uuid/uuid.dart` and
   `package:timezone/timezone.dart as tz` (both already used in the add screen).

2. **Chip row — `_QuickTimers`.** A `ConsumerWidget` styled like the existing
   `_TagChips` pills (rounded `t.field` container, `t.line` border, `body(13,
   …)` label) with a leading `Icons.timer_outlined` + small "Timer" label so the
   row reads as an action, not a filter. // ponytail: inline chips reusing the
   `_TagChips` look, not a new `TkChip` widget — same call the tag chips make.
   ```dart
   const _durations = [10, 20, 60];
   ```
   On chip tap:
   ```dart
   final prefs = await SharedPreferences.getInstance();
   final snooze = prefs.getInt('defaultSnooze') ?? 5;
   final r = quickTimerReminder(minutes, snoozeMinutes: snooze);
   await ref.read(reminderRepositoryProvider).save(r);
   if (context.mounted) {
     ScaffoldMessenger.of(context).showSnackBar(SnackBar(
       content: Text('Timer set for ${DateFormat('h:mm a').format(r.startDateTime)}'),
     ));
   }
   ```
   (`DateFormat` and `reminderRepositoryProvider` are already imported here.)

3. **Place it.** In `_HomeList.build`, add `const _QuickTimers()` to the
   `ListView` children right after `const _Header()` (before `_PauseBanner` /
   tag chips / hero). In `_EmptyState.build`, add `const _QuickTimers()` under
   the "Add a reminder" button so a first-run user can set one immediately. The
   home list is a `remindersStreamProvider` watcher, so the created timer streams
   into Today (and the hero if soonest) with no manual refresh.

## Done when

- `test/quick_timer_test.dart` (new) passes:
  - **Pure builder:** `quickTimerReminder(20, snoozeMinutes: 10, now: fixed)`
    returns a reminder with `rruleString == null`, `offsetMinutes == 0`,
    `isEnabled == true`, `isAlarm == true`, `nagMinutes == 0`, `snoozeMinutes ==
    10`, `title == '20 min timer'`, and `startDateTime ==
    fixed.add(Duration(minutes: 20))`; `createdAt == updatedAt == fixed`; `id`
    is non-empty.
  - **Fires via the single write path (widget tap, `_FakeRepo` from the
    `add_edit_test` harness):** pump `_QuickTimers` inside a `ProviderScope`
    overriding `reminderRepositoryProvider` with a fake that captures `save`,
    tap the "20 min" chip, and assert the captured reminder is a one-time
    reminder (`rruleString == null`) whose `startDateTime` is ~20 min ahead of
    now — proving the chip goes through `save` (not the DB/notification plugin
    directly).
- `flutter analyze` clean; all existing suites still pass (this only adds code —
  no existing behavior changes).
- [ ] Manual (device/emulator): on the home screen tap "10 min" → snackbar
  confirms the fire time, a "10 min timer" appears in Today and (if soonest)
  becomes the hero with a "in 10m" countdown. Wait it out (or set 1 min via a
  temporary durations tweak) → it rings as an alarm. Open it → detail/edit/delete
  and alarm history all work like any reminder.
- [ ] Manual: with zero reminders, the empty state also shows the timer chips and
  a tap creates the first reminder.

## Out of scope

- Natural-language input ("remind me in 45 min") — explicitly rejected in an
  earlier audit; buttons only.
- A custom-duration entry (long-press / "+" for an arbitrary N) — the fixed
  chips cover the common cases; add a custom option only if asked. // ponytail:
  const list, edit it to change the presets.
- A live countdown / stop/cancel timer UI — a quick timer is a normal reminder,
  so "cancel" = delete it from detail, which already exists. No dedicated timer
  screen.
- Per-timer alert style / sound / nag on creation — inherit the create defaults;
  the user edits the created reminder for anything else.
- Any repository, scheduler, DB schema, model, router, or settings change.
