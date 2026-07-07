---
status: in-progress
verified-by:
  - test/scheduler_test.dart
---

# Plan 19 — Pre-alarm heads-up (a gentle "Standup in 10 min" nudge)

**Outcome:** A reminder can opt into a **heads-up** — a plain, non-alarm
notification N minutes before it fires ("Standup in 10 min") — that is *additive*
(the real alarm still rings on time) and *always gentle* (posted on the quiet
notification channel even for alarm-style reminders), computed at reconcile time
from `startDateTime` + RRULE like every other fire, and stored as one nullable
column.

## Prereq

None. **No new dependency** — one extra `zonedSchedule` call per occurrence the
scheduler already loops over, one new column, one UI row. Adds a DB migration
(schemaVersion 10 → 11) and a `build_runner` regen of `database.g.dart`.

## Why this is not `offsetMinutes` (the honest gap)

I traced `occurrenceFireTimes` (`recurrence.dart:73`) end to end.
`offsetMinutes` is the **"Remind me"** lead: with nagging off, the occurrence's
*only* fire is `occ - offsetMinutes`, scheduled in the reminder's **own** style
(`isAlarm`). It does **not** add a fire — it *shifts the single fire earlier and
drops the at-time fire*. So an alarm reminder with `offset:10` gives one full
alarm 10 min "early" and nothing at the nominal time. That is "ring the whole
thing sooner", not "warn me, then ring."

A heads-up differs on three axes `offsetMinutes` cannot express:

1. **Additive** — the real fire (`occ - offsetMinutes`, plus any nags) is
   untouched; the heads-up is an *extra* fire before it.
2. **Always gentle** — posted on `takna_notifications` (`isAlarm:false`) even
   when the reminder is an alarm. `offsetMinutes` and every nag inherit
   `r.isAlarm`.
3. **Lead-time body** — "in N min", not the reminder's notes.

None exist today, so this is real new behavior, not a restyle. The two knobs
compose cleanly: the heads-up fires `headsUpMinutes` before whatever the real
first fire is (`occurrenceFireTimes(...).first`, i.e. `occ - offsetMinutes`), so
"5 min before + heads-up 10 min" = gentle nudge at `occ-15`, real alarm at
`occ-5`. Nothing about `occurrenceFireTimes` changes.

## Design decisions

- **One nullable column, `headsUpMinutes` (`null` = off).** Deliberately
  nullable, unlike sibling `nagMinutes`/`offsetMinutes` (non-nullable, `0`=off).
  Drift applies a column default only to Companion inserts, **not** to the
  generated `Reminder(...)` data-class constructor — a non-nullable-with-default
  column becomes a *required* constructor param, forcing `headsUpMinutes: 0` into
  every `Reminder(...)` literal across ~10 test files. Nullable defaults the
  field to `null` and touches nothing. // ponytail: nullable purely to dodge a
  mechanical constructor sweep; the scheduler/UI read `r.headsUpMinutes ?? 0`.
  Ceiling: one `?? 0` at each read site. Upgrade path: make it non-nullable in a
  later schema bump if the divergence from `nagMinutes` ever bites.
- **Heads-up lives in the scheduler loop, not `occurrenceFireTimes`.** That
  helper returns a bare `List<DateTime>` of *homogeneous* fires (all share the
  reminder's style + body) and is also used by the one-time `fired` filter and
  the nagging tests. The heads-up needs a *different* style and body, so folding
  it in would force the helper to return tagged times and break three call sites.
  Instead the scheduler adds a `headsUp`-flagged entry. // ponytail: kept the
  pure helper's signature; heads-up is one tagged tuple in the loop.
- **The `fired` one-time-disable filter is untouched.** The heads-up fires
  *before* `occurrenceFireTimes(...).first`, so it never extends `fires.last`;
  "has everything fired?" is unchanged. A one-time reminder whose real fire has
  passed had its (earlier) heads-up pass too — disable is still correct.
- **Fixed choices, reuses the segmented pattern.** `headsUpMinutes` is a small
  choice (Off / 5 / 10 / 30) via the existing `TkSegmented<int>`, not a free
  number.
- **No heads-up before a snooze fire.** A snooze is itself a "remind me later";
  pre-warning a deferral is noise. The snooze branch schedules its single fire as
  today.

## Context (files this touches)

- `lib/core/database/database.dart` — add `IntColumn get headsUpMinutes =>
  integer().nullable()();` (after `nagMinutes`, ~line 34), bump `schemaVersion`
  10 → 11, add `if (from < 11) await m.addColumn(reminders,
  reminders.headsUpMinutes);`. Regenerate `database.g.dart`.
- `lib/core/scheduler/scheduler.dart` — widen the `occurrences` tuple to carry a
  `headsUp` flag, add the heads-up entry in the occurrence loop, and branch
  `isAlarm`/`body` in the `schedule` call.
- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  a "Heads-up" `TkCard` mirroring the "Nag until dismissed" card (378-393), plus
  the `_headsUp` field, load in `_fillFrom`, and pass into the `Reminder(...)`
  build.
- `test/scheduler_test.dart` — extend the `_FakeNotifications` fake to record
  `isAlarm`/`body` per scheduled fire, add the `headsUp` param to its `_r`
  helper, and add the heads-up cases.

Not touched: `recurrence.dart` (`occurrenceFireTimes` unchanged),
`notification_service.dart` (already has the gentle `takna_notifications`
channel + the `isAlarm` switch in `schedule`), the home hero / detail (they show
the raw occurrence time, not fire times), and every `Reminder(...)` literal
elsewhere (nullable column → no constructor change).

## Steps

1. **DB column + migration.** In `Reminders`, after `nagMinutes`:
   ```dart
   // null = off; N = post a gentle (non-alarm) heads-up N minutes before the
   // real fire. Additive — the real alarm/notification still fires. Nullable
   // (unlike nagMinutes) so existing Reminder(...) literals need no change.
   IntColumn get headsUpMinutes => integer().nullable()();
   ```
   Bump `schemaVersion` to `11`; add
   `if (from < 11) await m.addColumn(reminders, reminders.headsUpMinutes);` at the
   end of `onUpgrade`. Regenerate:
   `dart run build_runner build --delete-conflicting-outputs`.

2. **Scheduler — additive gentle fire.** In `_reconcile()`:
   - Widen the queue tuple to
     `final occurrences = <({Reminder r, DateTime fireAt, bool headsUp})>[];`.
   - The snooze push adds `headsUp: false`.
   - In the occurrence loop, compute the fire set once and prepend the heads-up
     (earliest, so it wins its slot within the per-reminder budget):
     ```dart
     final headsUp = r.headsUpMinutes ?? 0;
     var count = 0;
     for (final occ in nextOccurrences(r, from, _perReminder)) {
       if (dismissed != null && !occ.isAfter(dismissed)) continue;
       final fires = occurrenceFireTimes(r, occ, _maxNags);
       if (headsUp > 0 && count < _perReminder) {
         final at = fires.first.subtract(Duration(minutes: headsUp));
         if (at.isAfter(floor)) {
           occurrences.add((r: r, fireAt: at, headsUp: true));
           count++;
         }
       }
       for (final fireAt in fires) {
         if (fireAt.isAfter(floor) && count < _perReminder) {
           occurrences.add((r: r, fireAt: fireAt, headsUp: false));
           count++;
         }
       }
     }
     ```
     (`fires.first` == `occ - offsetMinutes`, the real first fire — the heads-up
     lead is measured from *that*, so the gap to the real fire is exactly
     `headsUp` minutes. A heads-up whose time is already past is filtered by
     `at.isAfter(floor)`, leaving the real fire intact.)
   - In the `schedule` call, branch on `o.headsUp`:
     ```dart
     isAlarm: o.headsUp ? false : o.r.isAlarm,
     body: o.headsUp ? 'in ${o.r.headsUpMinutes} min' : o.r.notes,
     ```
     The distinct `fireAt` gives the heads-up its own `occurrenceNotificationId`,
     so it never collides with the real fire.
   // ponytail: a heads-up eats one of the reminder's 10 window slots, so a plain
   // daily+heads-up reminder queues ~5 days out instead of 10. Rolling-window
   // re-arm on every app-open/change tops it up — the same property nags rely
   // on. Only revisit if a reminder needs a deep pre-queued horizon.

3. **Add/Edit UI.** Add `int _headsUp = 0;` beside `int _nag = 0;`; load it in
   `_fillFrom` with `_headsUp = r.headsUpMinutes ?? 0;`; pass
   `headsUpMinutes: _headsUp == 0 ? null : _headsUp,` into the `Reminder(...)`
   build in `_save`. Below the "Nag until dismissed" `TkCard` (ends ~393), add a
   card modeled on it:
   ```dart
   TkCard(
     child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
       Row(children: [
         Icon(Icons.campaign_outlined, size: 20, color: t.ic1),
         const SizedBox(width: 13),
         Text('Heads-up', style: body(14, FontWeight.w600, t.ink)),
       ]),
       const SizedBox(height: 4),
       Text('A gentle notification before it fires — the alarm still rings on time.',
           style: body(12, FontWeight.w400, t.ink3)),
       const SizedBox(height: 12),
       TkSegmented<int>(
         options: const [0, 5, 10, 30],
         value: _headsUp,
         labelOf: (v) => v == 0 ? 'Off' : '$v min',
         onChanged: (v) => setState(() => _headsUp = v),
       ),
     ]),
   ),
   const SizedBox(height: 11),
   ```
   The caption is load-bearing: it is the only thing distinguishing this from the
   "Remind me / 5 min before" (offset) row, which shifts the alarm instead of
   adding a nudge. // ponytail: one caption, no help sheet — add more only if the
   two rows still confuse users.

## Done when

- `test/scheduler_test.dart` (extended) passes. Extend `_FakeNotifications` with
  index-aligned `final isAlarms = <bool>[];` and `final bodies = <String?>[];`
  populated in `schedule`, and add `int headsUp = 0` to its `_r` helper (mapped to
  `headsUpMinutes: headsUp == 0 ? null : headsUp`). New cases:
  - **Gentle pre-fire, real alarm intact:** a future **alarm** reminder
    (`offset:0`, `nag:0`, `headsUp:10`) schedules exactly **two** fires for its
    id; the earlier `when` is `primary − 10 min` with `isAlarm == false` and a
    body of `'in 10 min'`, the later is the occurrence time with
    `isAlarm == true`.
  - **Off is a no-op:** a future reminder with `headsUp:0` (→ `null`) schedules a
    single fire, `isAlarm == true` — byte-for-byte today's behavior.
  - **Past heads-up dropped, real fire kept:** start `now + 3 min`, `headsUp:10`
    → the heads-up (`now − 7 min`) is filtered; exactly one fire is scheduled
    (`isAlarm == true`), no gentle entry.
- `flutter analyze` clean; regenerated `database.g.dart` compiles; all existing
  suites pass unchanged — `database_default_test` still green (new column is
  nullable, defaults to `null`, existing `Reminder(...)` literals compile as-is),
  `nagging_test` untouched (`occurrenceFireTimes` unchanged).
- [ ] Manual (device/emulator): create an **alarm** reminder ~12 min out,
  "Remind me: At time", Heads-up "10 min". Confirm a **silent/gentle**
  notification "…/in 10 min" arrives ~10 min before, then the full **alarm** rings
  at the reminder time (proves additive + gentle).
- [ ] Manual: set the same reminder to **Notification** alert style — the
  heads-up and the real fire are both gentle; nothing rings.
- [ ] Manual: set Heads-up "Off" on an existing reminder, save — only the real
  fire happens (no stray gentle notification), confirming the off path.

## Out of scope

- Showing the heads-up time in the home hero / detail "next fire" — those display
  the occurrence, not fire times; unchanged.
- A heads-up before a **snooze** fire (a snooze is itself a deferral).
- Per-heads-up sound, or letting the heads-up carry the reminder's notes instead
  of the "in N min" body.
- A `defaultHeadsUp` setting/pref (settings screen unchanged).
- Multiple heads-ups per occurrence (e.g. 30 min *and* 5 min before) — one lead
  per reminder; add a second only if asked.
- Making `headsUpMinutes` non-nullable to match `nagMinutes` — a later schema
  bump if the divergence ever matters.
