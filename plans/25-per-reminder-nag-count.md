---
status: in-progress
verified-by:
  - test/nagging_test.dart
  - test/scheduler_test.dart
---

# Plan 25 — Per-reminder nag count

**Outcome:** A nagging reminder can choose *how many* times it re-rings (fewer,
not more) via a curated segmented picker, replacing the one-size-fits-all
`_maxNags = 8` ceiling (`scheduler.dart:27-30`) with a per-reminder `nagCount`
column read at reconcile time. The migration is behavior-neutral — every
existing reminder keeps today's 8 re-rings — and the picker only ever offers
counts the rolling window can actually deliver.

## Prereq

Plan 06 (nagging) is done — this repurposes its `_maxNags` const and the pure
`occurrenceFireTimes(r, occ, maxNags)` helper (`recurrence.dart:128`), which
already takes the cap as a parameter. Plan 19 (heads-up) established the
nullable-column precedent this reuses. **No new dependency.** Adds a DB
migration (schemaVersion 13 → 14) and a `build_runner` regen of
`database.g.dart`. Android-only; no iOS work.

## The window math (the HARD requirement — verified first)

I traced how a nag actually reaches the phone, end to end, before choosing the
option list:

- Nags are **scheduled up-front** as ordinary `zonedSchedule` fires that consume
  rolling-window slots (`scheduler.dart:116-121`, `_notifications.schedule` at
  127-140). They are **not** re-armed when one fires — a nag going off while the
  app is idle does **not** top up the queue. The window is only rebuilt on app
  open or any reminder change (the ponytail note at `scheduler.dart:105-108`;
  plan 06 step 3 says the same). So the number of nags a phone receives for one
  occurrence is bounded strictly by how many slots that occurrence gets *now*.
- The per-reminder budget is `_perReminder = 10` (enforced by
  `count < _perReminder` at lines 109 and 117); the shared queue cap is
  `_windowTotal = 60` (`.take(_windowTotal)`, line 127).
- One nagging occurrence's fire set (`occurrenceFireTimes`, `recurrence.dart:128`)
  is `before` (= `occ − offsetMinutes`, present only when `offsetMinutes > 0`) +
  the at-time ping + N nags. That is **`2 + N`** distinct fires when an offset is
  set, or **`1 + N`** when `offsetMinutes == 0` (the `before`/`occ` dedup).
- To deliver **all** N nags within the 10-slot per-reminder budget *regardless of
  whether the user also set an offset*, we need `2 + N ≤ 10` → **N ≤ 8**. That is
  precisely why `_maxNags` is 8. Offer N = 10 and a reminder that also has a
  "5 min before" offset would silently drop its 9th and 10th nag at the
  `count < _perReminder` cap — the exact reliability lie CLAUDE.md forbids ("the
  UI must never claim reliability it hasn't verified").

**Conclusion.** Nags are pre-queued, not re-armed, so the honest ceiling is the
verified `_maxNags = 8`. The knob is "nag **less**", not more. Curated options:
**`[2, 4, 8]`**, default **8** (today's exact behavior). Every option is ≤ 8, so
every option is fully delivered even with an offset set. Going above 8 would
require raising `_perReminder`, which eats the shared 60-slot window and starves
other reminders — explicitly out of scope. `_maxNags` **stays** as the verified
ceiling constant; the scheduler clamps the per-reminder value to it defensively.

## Design decisions

- **Nullable `nagCount` column, read as `r.nagCount ?? 8`.** Follows plan 19's
  `headsUpMinutes` precedent, not `nagMinutes`'s non-nullable-with-default style.
  Drift applies a column default only to Companion inserts, **not** to the
  generated `Reminder(...)` data-class constructor — a non-nullable-with-default
  column becomes a *required* constructor param, forcing `nagCount: 8` into every
  `Reminder(...)` literal across ~10 test files and the production build sites.
  Nullable defaults the field to `null` (→ read as 8) and touches nothing.
  // ponytail: nullable purely to dodge a mechanical constructor sweep; the one
  read site does `(r.nagCount ?? 8)`. Behavior-neutral: existing rows are NULL →
  8; new writes always store a concrete 2/4/8. Upgrade path: make it non-nullable
  in a later bump if the divergence from `nagMinutes` ever bites.
- **`nagCount` is irrelevant when nagging is off.** `occurrenceFireTimes` ignores
  `maxNags` entirely when `nagMinutes <= 0` (`recurrence.dart:130` returns
  `[before]`). So a reminder with nagging off carries a harmless default 8 and the
  picker is hidden — no coupling, no cleanup needed.
- **Constant → column-read is the whole reliability-core diff.** `_maxNags` stays;
  the two `occurrenceFireTimes(..., _maxNags)` call sites become
  `occurrenceFireTimes(..., (r.nagCount ?? 8).clamp(1, _maxNags))`. Nothing else in
  the reconcile loop changes.
- **The look-back span (`scheduler.dart:93-95`) stays at `_maxNags`.** It rewinds
  `nextOccurrences` by `nagMinutes * _maxNags` to keep an in-flight occurrence in
  the window. Using the ceiling (8) rather than the per-reminder count is
  *conservatively large*: it only ever reaches back further, and any older
  occurrence it catches has all its fires in the past → filtered by the
  `fireAt.isAfter(floor)` check at line 117. // ponytail: leave the look-back at
  the ceiling — a smaller, count-specific rewind would be a bigger diff for zero
  behavior gain (over-reach is already inert).
- **Curated picker, revealed only when nagging is on.** `nagCount` is a small
  choice (`TkSegmented<int>`), not a free number, mirroring the sibling
  nag/heads-up/snooze controls. It appears only when `_nag > 0`, using the exact
  `if (_isAlarm) ...[ ]` conditional-reveal spread the "Dismiss challenge" card
  already uses (`add_edit_reminder_screen.dart:609-631`).

## Context (files this touches)

- `lib/core/database/database.dart` — add `IntColumn get nagCount =>
  integer().nullable()();` after `nagMinutes` (~line 38); bump `schemaVersion`
  13 → 14; add `if (from < 14) await m.addColumn(reminders, reminders.nagCount);`
  at the end of `onUpgrade`. Regenerate `database.g.dart`.
- `lib/core/scheduler/scheduler.dart` — the two `occurrenceFireTimes(..., _maxNags)`
  calls (lines 67, 100) read the clamped per-reminder count; the `_maxNags`
  comment is repurposed from "fixed ceiling for everyone" to "verified deliverable
  ceiling; per-reminder nagCount is clamped to it". Look-back at 93-95 unchanged.
- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  a `_nagCount` field, load in `_fillFrom`, pass into the `Reminder(...)` build in
  `_save`, and a "Re-ring count" `TkSegmented<int>` revealed only when `_nag > 0`.
- `test/nagging_test.dart` — extend the pure `occurrenceFireTimes` cases to prove
  a lower count yields fewer fires and the count is honored exactly.
- `test/scheduler_test.dart` — extend the `_FakeNotifications` `_r` helper with a
  `nagCount` param and prove the scheduler threads the per-reminder count (fewer
  scheduled fires for a low count than the default).

Not touched: `recurrence.dart` (`occurrenceFireTimes` already parameterized on
`maxNags` — no signature change), `notification_service.dart`, the reconcile
occurrence/`fired` logic beyond the two constant→column reads, and every
`Reminder(...)` literal elsewhere (nullable column → no constructor change).

## Steps

1. **DB column + migration.** In `Reminders`, after `nagMinutes` (line 38):
   ```dart
   // null = default 8 re-rings; N = re-ring at most N times (see picker: 2/4/8).
   // Read as (nagCount ?? 8).clamp(1, _maxNags). Nullable (unlike nagMinutes) so
   // existing Reminder(...) literals need no change. Ignored when nagMinutes==0.
   IntColumn get nagCount => integer().nullable()();
   ```
   Bump `schemaVersion` to `14`; add
   `if (from < 14) await m.addColumn(reminders, reminders.nagCount);` at the end of
   `onUpgrade`. Regenerate:
   `dart run build_runner build --delete-conflicting-outputs`.

2. **Scheduler — read the per-reminder count (the minimal constant→column diff).**
   - In the `fired` filter (`scheduler.dart:67`), replace `_maxNags` with the
     clamped read:
     ```dart
     final fires = occurrenceFireTimes(
         r, r.startDateTime, (r.nagCount ?? 8).clamp(1, _maxNags));
     ```
   - In the reminder loop, add near the top of the `for (final r in reminders)`
     body a `final nags = (r.nagCount ?? 8).clamp(1, _maxNags);` and use it at
     line 100: `final fires = occurrenceFireTimes(r, occ, nags);`.
   - Repurpose the `_maxNags` comment (lines 27-30):
     ```dart
     // Verified deliverable ceiling: with the 10-slot per-reminder budget, one
     // occurrence fits before + at-time + 8 nags (see plan 25's window math). A
     // per-reminder nagCount is clamped to this — offering more would silently
     // drop nags whenever an offset is also set. Nags are pre-queued, not
     // re-armed, so this bound is real, not tunable per fire.
     static const _maxNags = 8;
     ```
   - Leave the look-back at lines 93-95 (`r.nagMinutes * _maxNags`) unchanged
     (conservative over-reach is inert; see Design decisions).

3. **Add/Edit UI.** Add `int _nagCount = 8;` beside `int _nag = 0;` (~line 54);
   in `_fillFrom` add `_nagCount = r.nagCount ?? 8;` (near line 142); in `_save`
   pass `nagCount: _nagCount` into the `Reminder(...)` build (near line 198).
   Inside the existing "Nag until dismissed" `TkCard` (lines 533-548), append a
   count picker revealed only when nagging is on, below the interval segmented:
   ```dart
   if (_nag > 0) ...[
     const SizedBox(height: 12),
     Text('How many times to re-ring before giving up.',
         style: body(12, FontWeight.w400, t.ink3)),
     const SizedBox(height: 8),
     TkSegmented<int>(
       options: const [2, 4, 8],
       value: _nagCount,
       labelOf: (v) => '$v×',
       onChanged: (v) => setState(() => _nagCount = v),
     ),
   ],
   ```
   Placing it inside the nag card (rather than a new card) keeps the reveal local
   to the control it qualifies and mirrors how the offset "custom" row nests under
   its own segmented. // ponytail: options 2/4/8 only — the verified ceiling is 8
   (window math above); no free number, no higher option the queue can't honor.

## Done when

- `test/nagging_test.dart` (extended, pure — no platform channels) passes:
  - **Lower count yields fewer fires:** `occurrenceFireTimes(r(nag:5, offset:15),
    occ, 2)` returns exactly `[occ−15, occ, occ+5, occ+10]` (before + at + 2 nags),
    strictly fewer than the same reminder at count 8.
  - **Count is honored exactly:** the number of strictly-after-`occ` entries equals
    the passed count for counts 2, 4, and 8 (guards the loop bound in
    `occurrenceFireTimes`).
  - Existing nag-off / full-pattern / offset-0-dedup cases still pass unchanged
    (`occurrenceFireTimes` signature is untouched).
- `test/scheduler_test.dart` (extended, using the in-memory DB + fake) passes.
  Add a `int nagCount = 8` param to the `_r` helper (mapped to
  `nagCount: nagCount`) and:
  - **Per-reminder count is threaded:** a future recurring reminder with
    `nag: 5, offset: 5, nagCount: 2` schedules strictly fewer fires for its id than
    an identical reminder with `nagCount: 8` — proving the scheduler reads the
    column, not the constant.
  - **Default is behavior-neutral:** a nagging reminder built with no `nagCount`
    (column NULL) schedules the same fire count as `nagCount: 8` (the pre-plan
    behavior).
  - **Clamp holds:** `nagCount: 99` schedules no more than the `nagCount: 8` count
    (defensive `.clamp(1, _maxNags)`; the picker never offers this).
  - Existing nagging/heads-up/serialization cases still pass unchanged.
- `flutter analyze` clean; regenerated `database.g.dart` compiles; all existing
  suites pass unchanged — `database_default_test` still green (new column is
  nullable, defaults to NULL → read as 8, existing `Reminder(...)` literals compile
  as-is), `test/add_edit_test.dart` unaffected by the conditional picker.
- [ ] Manual (device/emulator): create an alarm reminder ~2 min out, offset "5 min
  before", nag "Every 5 min", re-ring count **2×**. Let it ring; confirm it
  re-rings at most **2** times after the at-time fire, then stops on its own
  (without a Dismiss). Edit an existing nagging reminder → the count picker appears
  only while "Nag until dismissed" is on and defaults to **8×** for a
  reminder created before this change (behavior-neutral).

## Out of scope

- Any nag count **above 8** — the rolling window can't deliver it without raising
  `_perReminder` and starving the shared 60-slot queue (window math above).
- A free-form numeric count or per-nag interval — curated 2/4/8 choices only.
- Making `nagCount` non-nullable to match `nagMinutes` — a later schema bump if
  the divergence ever matters (same deferral plan 19 made for `headsUpMinutes`).
- A `defaultNagCount` setting/pref — the settings screen is unchanged; default is 8.
- Any change to *how* a nag fires (sound, escalation, dismissal, the `dismissedUntil`
  logic) — only the *count* is now per-reminder.
- Showing the re-ring count anywhere but the add/edit picker (home hero / detail
  are unchanged).
