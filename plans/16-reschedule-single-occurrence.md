---
status: in-progress
verified-by:
  - test/move_test.dart
---

# Plan 16 — Reschedule a single occurrence

**Outcome:** From a recurring reminder's detail screen the user can move just
one occurrence to a new time ("keep the daily 8am, but move *tomorrow's* to
3pm") — the reminder keeps its RRULE and stays enabled, that one instant fires
at the new time everywhere (hero, next-5 list, OS queue), and every other
occurrence is untouched. An Undo restores the original time.

## Prereq

None. Adds **no** new dependency — moves are stored in one new nullable column
and (de)coded with `dart:convert` (already imported in `recurrence.dart`); the
picker reuses Flutter's built-in `showDatePicker` / `showTimePicker`. Requires a
schema bump (10 → 11) and a `build_runner` regen of `database.g.dart`.

## Why not RDATE/EXDATE (the format question)

This is the exact precedent set by plan 07 (skip). CLAUDE.md mandates standard
iCalendar RRULE via the `rrule` package and forbids inventing a custom
recurrence format. A single-occurrence move is, in iCalendar terms, an EXDATE
(drop the original instant) **plus** an RDATE (add the relocated instant) — but
the pinned `rrule: ^0.2.18` models only the RRULE property and supports neither
EXDATE nor RDATE (verified in plan 07: `fromString`/`getInstances` have no
exclusion or extra-date concept). So we store the relocation ourselves, exactly
as skip stores its exclusion set.

This does **not** violate the never-store-derived-data rule: a move is *user
input* — an explicit choice, the same category as `snoozedUntil`, `skippedDates`
and `dismissedUntil`, all already stored columns. It is *not* computed from
`startDateTime` + RRULE. The RRULE itself stays standard and untouched; we keep a
tiny relocation map alongside it, which is what RDATE+EXDATE mean semantically.
// ponytail: home-grown move map only because the pinned rrule can't do
// RDATE/EXDATE. Ceiling: not portable to a real .ics export. Upgrade path if we
// ever add calendar export — emit each entry as one EXDATE + one RDATE line.

## Design decisions

- **What we store:** a JSON array of `[originalMillis, newMillis]` pairs decoded
  into a `Map<int,int>` (original occurrence millis → new occurrence millis), in
  a new nullable `movedDates` text column. Null = no moves (existing rows migrate
  cleanly). List-of-pairs, not a JSON object, so keys stay real ints — no
  `int.parse` on string keys — matching how `skippedDates` stores its list.
- **What the ints are:** epoch millis of the exact wall-time value
  `_rawOccurrences` emits — `DateTime(y, m, d, h, min)` (local, seconds zeroed).
  The original key is an RRULE occurrence; the new value is the picked target
  built the same way. Recomputed on any later reconcile, the original occurrence
  produces the identical key millis, so exact-equality matching is safe (same
  guarantee plan 07 relies on — no fuzzy windows).
- **Move = drop original + inject new, done in one place.** In `_rawOccurrences`
  the move map does two things: (a) any RRULE instant whose millis is a map
  **key** is dropped (the EXDATE half), and (b) the map **values** (relocated
  instants) still ahead of `after` are merged into the occurrence stream in
  sorted order (the RDATE half). Because every caller — `nextOccurrences`,
  `upcomingWithSkips`, `pastOccurrences`, `effectiveNextFire`, and the scheduler
  — routes through `_rawOccurrences`, the moved time appears everywhere and the
  OS queue rebuilds correctly on the next reconcile, with **zero** change to the
  scheduler, the hero, or `effectiveNextFire`.
- **Injecting the value (not remapping in place) is what makes the lookback
  problem disappear.** A relocated instant is stored explicitly, so we add it
  directly and filter it by `after` — we never have to expand the RRULE from
  before `after` to "find" a moved original. Concretely this is the only design
  that handles "move *today's* 8am (already past `after`) to 3pm (still ahead)":
  the RRULE won't emit the past 8am, but the stored 3pm value is injected anyway.
  A pure remap-in-place would lose that occurrence.
- **The stream stays lazy and sorted.** `getInstances` is an ascending infinite
  stream; the injected values are a small finite ascending list. `_rawOccurrences`
  becomes a `sync*` merge of the two so ordering is preserved (required by
  `pastOccurrences`' `takeWhile` and every `.take(count)`), without ever
  materialising the infinite RRULE stream.
- **Offset/nag anchor on the new time, for free.** The scheduler expands each
  occurrence via `occurrenceFireTimes(r, occ, maxNags)`; a moved occurrence
  arrives as its new time, so the lead-time and nag re-rings anchor on the new
  time automatically. No scheduler edit.
- **Recurring only.** Move is offered only when `rruleString != null`. Moving a
  one-time reminder is just editing its `startDateTime`, which already exists.
  The `_rawOccurrences` merge still handles a one-time reminder harmlessly (drop
  original by key, inject value), but the UI won't offer it.
  // ponytail: no move on one-time reminders; Edit covers that case.
- **Undo, but no move-management screen.** A moved occurrence shows in the next-5
  list at its new time with a "Moved" badge and an inline Undo (`unmove`) — the
  one realistic mistake. No separate "manage moved dates" list.
  // ponytail: inline Undo is the only un-move affordance; a management screen is
  // YAGNI until someone asks.
- **Move XOR Skip per row.** A normal recurring row offers both Skip and Move; a
  moved row offers only Undo; a skipped row keeps its existing Undo. We don't
  support skipping-a-moved or moving-a-skipped occurrence — meaningless combos.
  // ponytail: keep skip and move independent maps; no combined semantics.

## Context (files this touches)

- `lib/core/database/database.dart` — add
  `TextColumn get movedDates => text().nullable()();` (next to `skippedDates`,
  ~line 21), bump `schemaVersion` 10 → 11, add
  `if (from < 11) await m.addColumn(reminders, reminders.movedDates);` (mirrors
  the existing `addColumn` migration branches). `database.g.dart` regenerated by
  `build_runner`. Backup/restore (plan 03) round-trips it for free via
  drift-generated `toJson`/`fromJson`.
- `lib/features/reminders/domain/recurrence.dart` — add pure `encodeMoves` /
  `decodeMoves` helpers, rewrite `_rawOccurrences` as the `sync*` drop+inject
  merge, and extend `upcomingWithSkips`'s record with `movedFrom` so the UI can
  render the badge and call `unmove`. This is the one place the move becomes
  visible to every caller.
- `lib/features/reminders/data/reminder_repository.dart` — new
  `move(id, occurrence, to)` and `unmove(id, occurrence)`, each ending in one
  `reconcile()` (the established single-write-path shape; `Value` is already
  imported for the nullable-column `copyWith`).
- `lib/features/reminders/presentation/screens/reminder_detail_screen.dart` —
  the per-occurrence row already has Skip/Undo pills; add a "Move" pill on normal
  recurring rows (opens the native date+time pickers seeded with the occurrence),
  and for a `movedFrom != null` row show a "Moved" badge + Undo (`unmove`).
- `test/move_test.dart` — **new** (sits alongside `skip_test.dart` /
  `recurrence_test.dart` / `scheduler_test.dart`).

Not touched: `scheduler.dart` (already routes through `nextOccurrences` /
`occurrenceFireTimes`), `effectiveNextFire`, `home_screen.dart`, notifications,
providers.

## Steps

1. **Schema.** In `database.dart` add
   `TextColumn get movedDates => text().nullable()();` beside `skippedDates`,
   bump `schemaVersion` to `11`, and add
   `if (from < 11) await m.addColumn(reminders, reminders.movedDates);` to the
   `onUpgrade` chain. Regenerate:
   `dart run build_runner build --delete-conflicting-outputs`.

2. **Pure codec — `recurrence.dart`.** Alongside `decodeSkips`/`encodeSkips`:
   ```dart
   /// User-relocated occurrences: original occurrence millis → new occurrence
   /// millis (both the wall-time value _rawOccurrences emits). Not derived data
   /// — explicit user input, like skippedDates.
   Map<int, int> decodeMoves(String? raw) => raw == null
       ? {}
       : {for (final p in jsonDecode(raw) as List) (p as List)[0] as int: p[1] as int};

   String encodeMoves(Map<int, int> moves) =>
       jsonEncode([for (final e in moves.entries) [e.key, e.value]]);
   ```

3. **Drop + inject merge — `_rawOccurrences`.** Rewrite it as a `sync*`
   generator that keeps the RRULE stream lazy while dropping moved originals and
   merging in the relocated instants, sorted:
   ```dart
   Iterable<DateTime> _rawOccurrences(Reminder r, DateTime after) sync* {
     final moves = decodeMoves(r.movedDates);
     // RDATE half: relocated instants still ahead of `after`, ascending.
     final injected = (moves.values
             .map(DateTime.fromMillisecondsSinceEpoch)
             .where((d) => d.isAfter(after))
             .toList()
           ..sort())
         .iterator;
     var hasNext = injected.moveNext();

     Iterable<DateTime> base() {
       if (r.rruleString == null) {
         return (r.startDateTime.isAfter(after) &&
                 !moves.containsKey(r.startDateTime.millisecondsSinceEpoch))
             ? [r.startDateTime]
             : const [];
       }
       final rule = RecurrenceRule.fromString(r.rruleString!.startsWith('RRULE:')
           ? r.rruleString!
           : 'RRULE:${r.rruleString!}');
       final s = r.startDateTime;
       final startUtc = DateTime.utc(s.year, s.month, s.day, s.hour, s.minute);
       final a = after;
       final afterUtc =
           DateTime.utc(a.year, a.month, a.day, a.hour, a.minute, a.second);
       final instances = afterUtc.isBefore(startUtc)
           ? rule.getInstances(start: startUtc)
           : rule.getInstances(start: startUtc, after: afterUtc);
       // EXDATE half: drop any occurrence the user relocated.
       return instances
           .map((d) => DateTime(d.year, d.month, d.day, d.hour, d.minute))
           .where((d) => !moves.containsKey(d.millisecondsSinceEpoch));
     }

     for (final b in base()) {
       while (hasNext && !injected.current.isAfter(b)) {
         yield injected.current;
         hasNext = injected.moveNext();
       }
       yield b;
     }
     // Trailing injected values only reachable when base() is finite (one-time).
     while (hasNext) {
       yield injected.current;
       hasNext = injected.moveNext();
     }
   }
   ```
   Skip filtering is unchanged — it still runs in `nextOccurrences` /
   `upcomingWithSkips` / `pastOccurrences` on whatever `_rawOccurrences` emits
   (for a moved occurrence, that's the new time). // ponytail: the RRULE
   expansion body is duplicated verbatim from the old function, just wrapped —
   no behavior change on reminders with no moves (empty map → `base()` unchanged,
   `injected` empty → the generator yields exactly the old sequence).

4. **Expose `movedFrom` — `upcomingWithSkips`.** So the detail row can show the
   badge and call `unmove`, extend the record with the original time:
   ```dart
   List<({DateTime at, bool skipped, DateTime? movedFrom})> upcomingWithSkips(
       Reminder r, DateTime after, int count) {
     final skips = decodeSkips(r.skippedDates);
     final origByNew = {
       for (final e in decodeMoves(r.movedDates).entries) e.value: e.key
     };
     return _rawOccurrences(r, after).take(count).map((d) {
       final ms = d.millisecondsSinceEpoch;
       return (
         at: d,
         skipped: skips.contains(ms),
         movedFrom: origByNew.containsKey(ms)
             ? DateTime.fromMillisecondsSinceEpoch(origByNew[ms]!)
             : null,
       );
     }).toList();
   }
   ```
   Existing `.at` / `.skipped` readers (detail UI, `skip_test`) keep working; the
   new field is additive.

5. **Repository — `move` / `unmove`.** Mirror `skip`/`unskip`:
   ```dart
   /// Relocates one specific RRULE occurrence to [to]. Recurring only.
   Future<void> move(String id, DateTime occurrence, DateTime to) async {
     final r = await _db.getById(id);
     if (r == null || r.rruleString == null) return;
     final moves = decodeMoves(r.movedDates)
       ..[occurrence.millisecondsSinceEpoch] = to.millisecondsSinceEpoch;
     await _db.upsert(r.copyWith(
         movedDates: Value(encodeMoves(moves)), updatedAt: DateTime.now()));
     await _scheduler.reconcile();
   }

   /// Undoes a move, keyed on the *original* occurrence time.
   Future<void> unmove(String id, DateTime occurrence) async {
     final r = await _db.getById(id);
     if (r == null) return;
     final moves = decodeMoves(r.movedDates)
       ..remove(occurrence.millisecondsSinceEpoch);
     await _db.upsert(r.copyWith(
         movedDates: Value(encodeMoves(moves)), updatedAt: DateTime.now()));
     await _scheduler.reconcile();
   }
   ```

6. **Detail UI.** In the next-5 row (`reminder_detail_screen.dart`, ~line 213
   where the Skip/Undo pill lives), branch on the new record fields:
   - `movedFrom != null` → the row already displays the new `at`; add a small
     "Moved" chip (reuse the `t.accentSoft` pill style) and swap the trailing
     pill to **Undo** → `ref.read(reminderRepositoryProvider).unmove(reminderId, next5[i].movedFrom!)`.
   - normal recurring, not skipped → keep the **Skip** pill and add a **Move**
     pill beside it. On tap, seed the native pickers with the occurrence and
     write the result:
     ```dart
     final o = next5[i].at;
     final d = await showDatePicker(
         context: context, initialDate: o,
         firstDate: DateTime.now(), lastDate: o.add(const Duration(days: 365)));
     if (d == null || !context.mounted) return;
     final tod = await showTimePicker(
         context: context, initialTime: TimeOfDay.fromDateTime(o));
     if (tod == null || !context.mounted) return;
     await ref.read(reminderRepositoryProvider)
         .move(reminderId, o, DateTime(d.year, d.month, d.day, tod.hour, tod.minute));
     ```
   The detail screen already `ref.watch`es the reminder and rebuilds on any DB
   write (`skipLoadingOnReload: true`), so the hero and next-5 refresh after
   move/unmove with no manual refresh. // ponytail: two native pickers, no custom
   reschedule sheet; add one only if the two-step flow annoys users.

## Done when

- `test/move_test.dart` (new) passes:
  - **Codec round trip:** `decodeMoves(encodeMoves({a: b, c: d}))` equals
    `{a: b, c: d}`; `decodeMoves(null)` is empty.
  - **Inject (pure), future→future:** a `FREQ=DAILY` reminder with the 2nd
    upcoming occurrence moved +7h → `nextOccurrences(r, after, 4)` omits the
    original instant, contains the +7h instant, still returns 4 items, and the
    result is sorted ascending.
  - **Inject past→future (the lookback case):** with `after` set *between* an
    occurrence's original time and its moved (later, same-day) time, the moved
    instant still appears in `nextOccurrences(r, after, n)` even though the RRULE
    would never emit the original past that `after`.
  - **Others untouched:** moving one occurrence leaves the remaining occurrences
    identical to the unmoved expansion (minus the original, plus the new,
    re-sorted).
  - **`upcomingWithSkips` flags the move:** the relocated row's `at` is the new
    time and its `movedFrom` is the original; unrelated rows have
    `movedFrom == null`.
  - **Repository + reconcile (DB + fake scheduler, reusing the
    `skip_test`/`scheduler_test` `_FakeNotifications`):** on a recurring reminder,
    `move` persists the pair in `movedDates`, and a subsequent `reconcile()`
    schedules the **new** fireAt and **not** the original. `move` on a one-time
    reminder writes nothing. `unmove` with the original instant restores the
    original to the queue and clears the column.
- `flutter analyze` clean; all existing suites (`skip`, `recurrence`,
  `scheduler`, `detail_snooze`, `backup`, `database_default`, …) still pass. The
  `database_default_test` still holds after the bump (`movedDates` defaults to
  null; other defaults unchanged).
- Add an old-backup guard like `skip_test`'s: a pre-16 backup JSON without the
  `movedDates` key decodes with a null column.
- [ ] Manual (device/emulator): create a daily 8am reminder; open detail; on
  tomorrow's row tap **Move** → pick 3pm → the row shows 3pm with a "Moved" badge,
  the hero/next-5 reflect it, and (verify via the next-fire label / no 8am ring)
  tomorrow rings at 3pm while every other day still rings at 8am. Tap **Undo** →
  the row returns to 8am.
- [ ] Manual: move an occurrence, force-quit and reopen the app → the move
  survives (stored in the DB, re-armed on open).

## Reconcile implications

None new. `Scheduler._reconcile` already rebuilds the OS queue from
`nextOccurrences` + `occurrenceFireTimes`, both of which now flow the relocated
time through `_rawOccurrences` — so the original fireAt drops from the queue and
the new one is scheduled (with correct offset/nag anchoring) on the reconcile
that `move` triggers, with zero scheduler-code change. Moves are stored (a real
column), survive reboot/reinstall like any other field, and are recomputed
against the live RRULE every reconcile (idempotent, self-healing). Past moved
instants self-prune at read (`injected` filters `> after`).

## Out of scope

- **Move from the home screen.** The detail-screen row action delivers the
  feature; a home long-press/swipe menu is a separate UI item — add if asked.
- Moving a one-time reminder (Edit covers that) or moving an arbitrary
  *skipped*/already-*moved* occurrence (Undo first).
- A "manage moved dates" screen; moving multiple occurrences to the same target;
  dragging on a calendar grid (month-grid is out of scope for v1 per CLAUDE.md).
- Exporting moves as real iCalendar RDATE/EXDATE lines — relevant only if
  calendar export is ever added.
- Auto-pruning past moved pairs from the column (inert once behind `after`; the
  map is tiny). // ponytail: prune only if a reminder somehow accumulates
  thousands of moves.
