---
status: in-progress
verified-by:
  - test/recurrence_end_test.dart
---

# Plan 18 — Recurrence end condition (until date / after N times)

**Outcome:** When a reminder repeats, the add/edit form gains an "Ends" card —
Never (default), On date, or After N times — that bakes a standard `UNTIL=` or
`COUNT=` onto the stored RRULE, so a recurring reminder can stop on its own; the
scheduler, home, detail, and widget need no changes because they already expand
the RRULE at read time.

## Prereq

None. **No new dependency, no schema change.** The end condition lives inside
the existing `rruleString` column as standard RRULE parts. `nextOccurrences`
already expands that string via `rrule: ^0.2.18`, which supports UNTIL and COUNT
natively — so the domain, scheduler, providers, home, detail, and widget are all
untouched.

## The format question (what the installed rrule supports)

CLAUDE.md mandates standard iCalendar RRULE via the `rrule` package and forbids a
custom format. Verified against the pinned `rrule-0.2.18` source:

- `RecurrenceRule` has native `until` (`DateTime?`) and `count` (`int?`) fields,
  and the string codec parses/emits `UNTIL=` and `COUNT=`
  (`lib/src/codecs/string/{decoder,encoder}.dart`). Exactly one of the two may be
  set (asserted by the decoder).
- **UNTIL is bounded correctly in this codebase's frame.** `_rawOccurrences`
  stamps wall-clock components as UTC (`DateTime.utc(...)`) and the iterator
  compares `result > rrule.until`. So we emit UNTIL as an end-of-day UTC-stamped
  wall time, `UNTIL=YYYYMMDDT235959Z`, in the same wall-time-as-UTC frame — the
  whole chosen end day is included, later days excluded.
- **COUNT counts from the true series start, even through `after`.** In
  `lib/src/iteration/iteration.dart` the `count--` fires for every generated
  occurrence `>= start` regardless of the `after` filter (the fast-forward
  optimization at line ~35 is explicitly skipped when `count != null`). So
  `nextOccurrences(r, after, n)` — which passes `after` — still terminates the
  series after N occurrences from `startDateTime`, with **zero** change to the
  expander. Verified in the source; a test locks it (see Done when).

Conclusion: this is pure standard RRULE. We append `;UNTIL=…` / `;COUNT=…` to the
string the recurrence UI already builds, and parse it back when editing.

## Design decisions

- **Both UNTIL and COUNT, one small card.** The feature is explicitly "until date
  *and/or* N times", both map to native RRULE, and both cost the same here (the
  expander is unchanged either way). The only added surface for COUNT over
  UNTIL-only is one extra segment plus a reused number dialog. // ponytail: if a
  reviewer wants this leaner, COUNT is the one to cut — "until date" (vacation
  ends) is the more common ask; drop the third segment and the count dialog.
- **New "Ends" card in `add_edit_reminder_screen`, not the recurrence sheet.**
  The sheet is a tap-a-preset-and-close picker returning only an rrule; threading
  an end date/count through it and applying it to every preset is awkward. A
  sibling card under "Repeat", shown only when `_rrule != null`, is cleaner and
  leaves `recurrence_sheet.dart` untouched.
- **End condition is separate form state, combined only at save.** `_until`
  (`DateTime?`) and `_count` (`int?`) live alongside `_rrule`, which stays the
  *base* rule (FREQ/INTERVAL/BYDAY) the sheet and `_toggleDay` already
  manipulate. If UNTIL/COUNT were baked into `_rrule`, the sheet's preset-match
  (`widget.current == 'FREQ=DAILY'`) and `_toggleDay`'s BYDAY regex would break.
  `_save` merges base + end into the final `rruleString`; `_fillFrom` splits a
  stored rule back into base + end. // ponytail: keeps every existing rrule
  manipulation working verbatim — the merge/split is the only new logic.
- **Elapsed series needs no new UI.** When UNTIL passes or COUNT is exhausted,
  `nextOccurrences` returns empty → `effectiveNextFire` returns null → home's
  `_ReminderRow` already shows "No upcoming" and the row drops into the Upcoming
  bucket, exactly like a past one-time reminder (verified in `home_screen.dart`
  lines 375–379, 157–160). The hero skips it (`next != null` guard). No "Ended"
  badge, no auto-disable. // ponytail: "No upcoming" already communicates a dead
  series; an Ended state is extra derived UI nobody asked for.
- **`recurrenceLabel` unchanged.** Its regexes key off `FREQ`/`INTERVAL`/`BYDAY`;
  appended `UNTIL=`/`COUNT=` never false-match them (checked). A daily-with-UNTIL
  still badges "Daily", which is correct until it ends. Left alone.

## Context (files this touches)

- `lib/features/reminders/domain/recurrence.dart` — add two **pure** helpers:
  `splitRrule` (stored string → base + `until` + `count`) and `withEndCondition`
  (base + until/count → merged string, UNTIL formatted end-of-day-Z, at most one
  set). Next to `recurrenceLabel`; unit-tested without a widget. `nextOccurrences`
  and everything else in this file is **unchanged**.
- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  new `_until`/`_count` state, an "Ends" `TkCard`, and merge/split calls in
  `_save`/`_fillFrom`. This is the whole feature's UI.
- `test/recurrence_end_test.dart` — **new** (sits by `recurrence_test.dart`).

Not touched: `scheduler.dart`, `reminder_repository.dart`, `database.dart`,
`recurrence_sheet.dart`, `home_screen.dart`, `reminder_detail_screen.dart`,
providers, notifications, the widget. All expand the RRULE already.

## Steps

1. **Pure helpers — `recurrence.dart`.** Add below `recurrenceLabel`:
   ```dart
   /// Splits a stored RRULE into its base recurrence and its end condition.
   /// At most one of until/count is ever present (RFC + rrule enforce it).
   ({String base, DateTime? until, int? count}) splitRrule(String rrule) {
     final until = RegExp(r'UNTIL=(\d{4})(\d{2})(\d{2})').firstMatch(rrule);
     final count = RegExp(r'COUNT=(\d+)').firstMatch(rrule);
     final base = rrule.replaceAll(RegExp(r';?(UNTIL|COUNT)=[^;]*'), '');
     return (
       base: base,
       until: until == null
           ? null
           : DateTime(int.parse(until.group(1)!), int.parse(until.group(2)!),
               int.parse(until.group(3)!)),
       count: count == null ? null : int.parse(count.group(1)!),
     );
   }

   /// Appends UNTIL (whole-day, UTC-stamped to match _rawOccurrences' frame) or
   /// COUNT to a base RRULE. until wins if both are somehow set; neither → base.
   String withEndCondition(String base, {DateTime? until, int? count}) {
     if (until != null) {
       String p(int n) => n.toString().padLeft(2, '0');
       return '$base;UNTIL=${until.year}${p(until.month)}${p(until.day)}T235959Z';
     }
     if (count != null) return '$base;COUNT=$count';
     return base;
   }
   ```

2. **Form state + split on load — `add_edit_reminder_screen.dart`.** Add fields
   `DateTime? _until;` and `int? _count;`. In `_fillFrom`, replace
   `_rrule = r.rruleString;` with a split so `_rrule` holds the base only:
   ```dart
   if (r.rruleString == null) {
     _rrule = null;
   } else {
     final parts = splitRrule(r.rruleString!);
     _rrule = parts.base;
     _until = parts.until;
     _count = parts.count;
   }
   ```
   (Do this for both edit and copy — the split runs before the `asCopy` identity
   block, so a duplicate carries the end condition too.) Keep `_loadedRrule`
   holding the **full** stored string for the schedule-change check in step 4.

3. **"Ends" card.** Directly after the Repeat `TkCard` (screen line ~273), add
   `if (_rrule != null)` a `TkCard` matching the sibling cards
   (`Icons.event_available` + `body(14, w600)` title "Ends", then a
   `TkSegmented<int>` with three options — 0 Never / 1 On date / 2 After):
   ```dart
   TkSegmented<int>(
     options: const [0, 1, 2],
     value: _until != null ? 1 : _count != null ? 2 : 0,
     labelOf: (v) => switch (v) { 0 => 'Never', 1 => 'On date', _ => 'After' },
     onChanged: (v) async {
       if (v == 0) return setState(() { _until = null; _count = null; });
       if (v == 1) {
         final d = await showDatePicker(
             context: context,
             initialDate: _until ?? _date.add(const Duration(days: 30)),
             firstDate: _date,               // never before the anchor/start
             lastDate: DateTime.now().add(const Duration(days: 365 * 5)));
         if (d != null) setState(() { _until = d; _count = null; });
       } else {
         final n = await _promptCount(context, _count ?? 10);
         if (n != null) setState(() { _count = n; _until = null; });
       }
     },
   ),
   ```
   Below the segment, a contextual read-out row (reuse the accent-chip style from
   the "when" card): when `_until != null` show
   `DateFormat('EEE, MMM d, y').format(_until!)` and re-open the date picker on
   tap; when `_count != null` show `'$_count times'` and re-open the count
   dialog. `_promptCount` is a copy of the existing `_promptMinutes` dialog
   (bottom of file) that clamps to `>= 1` (`(int.tryParse(...) ?? 0).clamp(...)`)
   — a stepper is YAGNI. // ponytail: reuse the number-dialog pattern already in
   this file; no new widget.

4. **Merge on save — `_save`.** Build the final rule and compare the *combined*
   string against the loaded one so editing only the end condition still counts
   as a schedule change (and won't be missed):
   ```dart
   final rrule = _rrule == null
       ? null
       : withEndCondition(_rrule!, until: _until, count: _count);
   final scheduleChanged = rrule != _loadedRrule ||
       (_needsDate ? _date != _loadedDate : /* unchanged time-of-day check */);
   ```
   Pass `rruleString: rrule` into the `Reminder(...)`. When both end fields are
   null, `withEndCondition` returns the base unchanged, so a plain recurring
   reminder saves byte-identical to today (and `scheduleChanged` stays false on a
   no-op edit).

5. **Reset end condition when the base recurrence changes.** In the Repeat card's
   `onTap`, when the sheet result flips repeat off or to a different rule, clear
   the stale end fields:
   ```dart
   if (result != null) setState(() {
     _rrule = result.rrule;
     if (result.rrule == null) { _until = null; _count = null; }
   });
   ```
   // ponytail: only clear on "does not repeat"; changing DAILY→WEEKLY keeping the
   same end date is fine and probably intended.

## Done when

- `test/recurrence_end_test.dart` (new) passes, all against the real
  `nextOccurrences` / `_rawOccurrences` (no widget):
  - **UNTIL bounds the series:** a `FREQ=DAILY;UNTIL=…` rule (anchor at 09:00,
    until 5 days out) expanded from before the anchor returns exactly the
    occurrences on/through the until day and none after it.
  - **COUNT caps from the start:** `FREQ=DAILY;COUNT=3` from the anchor yields
    exactly 3 occurrences; querying `nextOccurrences(r, anchor+3d, 5)` returns
    empty (series exhausted). And with `after` in the *middle*
    (`FREQ=DAILY;COUNT=5`, after = anchor+2d exclusive) exactly 2 occurrences come
    back — proving COUNT anchors at `startDateTime`, not at `after`.
  - **`splitRrule` / `withEndCondition` round-trip:** `withEndCondition('FREQ=DAILY',
    until: d)` then `splitRrule(...)` recovers `base == 'FREQ=DAILY'` and the same
    y/m/d; likewise for `count`; a bare `'FREQ=WEEKLY;BYDAY=MO'` splits to itself
    with null/null; only one of until/count ever survives a merge.
  - **Elapsed series → empty:** after the last occurrence, `effectiveNextFire`
    returns null (so home shows "No upcoming", covered by existing behavior).
- `flutter analyze` clean; all existing suites still pass (recurrence, scheduler,
  detail_snooze, database_default_test — no schema touched).
- [ ] Manual (device/emulator): create a daily reminder, Ends = On date tomorrow
  → detail's "next 5" shows only through tomorrow; the day after, the reminder
  reads "No upcoming" on home and never rings.
- [ ] Manual: create a daily reminder, Ends = After 3 times → exactly 3 fires
  then "No upcoming".
- [ ] Manual: edit an existing recurring reminder, set an end date, save, reopen
  → the Ends card shows the same date (round-trips); switch to After N and back
  to Never and confirm it clears.
- [ ] Manual: a plain recurring reminder with Ends = Never saves and behaves
  exactly as before (no regression to the endless case).

## Out of scope

- End condition in the recurrence bottom sheet (kept in the add/edit card).
- An "Ended" badge or auto-disabling a finished series — "No upcoming" already
  says it. Add only if users find it unclear.
- A number stepper for COUNT (the reused text dialog is enough).
- Exporting to real `.ics` — the RRULE is already standard; export itself is out
  of scope for v1 per CLAUDE.md.
- Combining UNTIL *and* COUNT (RFC forbids both; the UI enforces one).
