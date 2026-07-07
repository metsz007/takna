---
status: in-progress
verified-by:
  - test/checklist_test.dart
---

# Plan 32 — Checklist items on a reminder

**Outcome:** A reminder can carry a short checklist of sub-items (e.g. a meds
reminder that lists "Pill A / Pill B / Vitamin D"), entered as one-item-per-line
text in add/edit, shown on the detail screen and on the full-screen ring UI. It
stores lazily as **one nullable newline-delimited text column** on `reminders`
(the exact shape `notes` already uses), split for display by a small
`checklistItems()` helper. Ring-time check-off is **display-only with an
ephemeral local tick** — nothing is persisted, so each occurrence starts with a
fresh, unticked list. A reminder with no checklist looks exactly like today
everywhere — no card, no gap, no label.

## Prereq

One schema bump: `schemaVersion` 14 → 15 and a single `addColumn`. No new
dependency, no scheduler/notification change (the checklist is inert data the
scheduler ignores, same as `tag`). Plan 24 (notes on the ring screen) is the
direct template for the ring render and the shared `getById` read. The
newline-delimited text column follows the established list-in-a-text-column
pattern already on this table (`skippedDates`, `movedDates`,
`database.dart:19-25`).

## What already exists (traced)

- **A child table would be over-built — the table already stores lists in text
  columns.** `skippedDates` and `movedDates` (`database.dart:19-25`) are JSON
  arrays in a single nullable `TextColumn`; `notes` (`database.dart:9`) is plain
  nullable free text. A checklist is a handful of short single-line strings — a
  child `ChecklistItems` table would need `createTable`, a join, its own write
  path and its own reconcile-independence argument, all to model a list that
  already round-trips fine as text. **Decision: one nullable text column
  `checklist`, newline-delimited (one item per line).** Newline beats JSON here:
  the items are single-line strings a `TextField` line-break already separates,
  so a newline can never appear *inside* an item — no encode/decode, no
  escaping, no helper pair like `encodeSkips`/`decodeSkips`. Read = split on
  `\n`, trim, drop blanks. Write = the multi-line controller text, trimmed to
  null (exactly like `notes`).
- **`notes` is the whole blueprint — this plan clones its flow on all three
  surfaces.**
  - *add/edit:* `_notes` controller declared (`add_edit_reminder_screen.dart:38`),
    seeded in `_fillFrom` (`:129`, `_notes.text = r.notes ?? ''`), saved
    trim-to-null (`:190`). `checklist` mirrors each line verbatim.
  - *detail:* the `NOTES` `TkCard` renders only when `r.notes != null`
    (`reminder_detail_screen.dart:194-205`). The checklist card sits right after
    it, rendered only when the split list is non-empty.
  - *ring:* plan 24 reads `r?.notes` inside the **existing** single `getById`
    (`alarm_screen.dart:68-78`) and renders it under the title
    (`:194-201`). The checklist reads `r?.checklist` in the *same* `setState`
    and renders just below the notes block.
- **The ring screen's one read path.** `alarm_screen.dart:68` does exactly one
  repository read in `initState`, already resolving `soundKey`, `challenge`, and
  `notes` off the same `Reminder` row. `checklist` is another column on that row
  — read it in the same `.then`, no second fetch (respects CLAUDE.md's
  one-directional flow and plan 24's "one read path").
- **The migration chain.** `onUpgrade` (`database.dart:102-121`) is a simple
  `if (from < N)` ladder; the last rung is `from < 14`
  (`:119`). This adds `if (from < 15) await m.addColumn(reminders,
  reminders.checklist);` and bumps `schemaVersion` to 15 (`:99`).
- **Backup needs no change.** `encodeBackup`/`decodeBackup` use drift's generated
  `r.toJson()` / `Reminder.fromJson` (`backup.dart:9-33`). Because `checklist` is
  **nullable**, an old export that lacks the key decodes to `null` — no defaults
  injection needed (the `nagMinutes`/`isTemplate` injection at `:30-33` exists
  only because those are non-nullable). New exports carry it for free.
- **Nullable column ⇒ existing `Reminder(...)` literals compile unchanged.**
  Drift makes a nullable column an *optional* constructor param (as with
  `nagCount`, `headsUpMinutes`, `notes`). Every `Reminder(...)` in the screens and
  the test fakes omits it and stays valid.
- **`recurrence.dart` is the home for the list-parse helper.** It already exports
  the table's list (de)serializers (`decodeSkips`/`encodeSkips`/`decodeMoves`,
  imported by `reminder_repository.dart:5`). The one-line `checklistItems(String?)`
  split belongs there beside them — no new file for one function.

## Context (files this touches)

- `lib/core/database/database.dart` — new `TextColumn get checklist` (nullable);
  `schemaVersion` 14 → 15; one `addColumn` rung in `onUpgrade`.
- `lib/features/reminders/domain/recurrence.dart` — new top-level
  `List<String> checklistItems(String? raw)` (split/trim/drop-blanks).
- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  `_checklist` controller; seed in `_fillFrom`; save trim-to-null; a multi-line
  `TextField` under the notes field.
- `lib/features/reminders/presentation/screens/reminder_detail_screen.dart` — a
  `CHECKLIST` `TkCard` after the `NOTES` card, one row per item.
- `lib/features/reminders/presentation/screens/alarm_screen.dart` — `_checklist`
  state + ephemeral `_checked` set; set in the existing `getById().then`; render
  tappable ticked rows under the notes block.
- `test/checklist_test.dart` — **new**; parse-helper unit, DB round-trip,
  add/edit persistence, ring render + tick + SAFETY.

No repository, scheduler, notification-service, router, or backup change.

## Steps

1. **Column + migration (`database.dart`).** Add next to `notes` (`:9`):
   ```dart
   // Optional sub-items, one per line (newline-delimited free text). Split for
   // display via checklistItems(); a memory aid shown on detail + ring, never
   // derived, scheduler ignores it (like `tag`). Null = no checklist.
   TextColumn get checklist => text().nullable()();
   ```
   Bump `int get schemaVersion => 15;` (`:99`) and append the rung after
   `from < 14` (`:119`):
   ```dart
   if (from < 15) await m.addColumn(reminders, reminders.checklist);
   ```
   // ponytail: one text column, newline-delimited — not a child table and not
   // JSON. Ceiling: if an item ever needs its own fields (a per-item due time,
   // a stored done-flag), promote to a child table then. Single-line strings
   // don't earn that today.

2. **Parse helper (`recurrence.dart`).** Add beside the skip/move (de)coders:
   ```dart
   /// The checklist stored one item per line, split for display. Surrounding
   /// whitespace and blank lines are dropped. Null/empty → no items.
   List<String> checklistItems(String? raw) => (raw ?? '')
       .split('\n')
       .map((s) => s.trim())
       .where((s) => s.isNotEmpty)
       .toList();
   ```
   // ponytail: no encode side — the raw controller text IS the stored form
   // (see step 3 save). A newline can't occur inside a single-line item, so
   // split is lossless; no JSON, no escaping.

3. **Add/edit (`add_edit_reminder_screen.dart`).**
   - Declare next to `_notes` (`:38`): `final _checklist = TextEditingController();`
     (no `dispose` — this state class disposes none of its controllers; match
     the existing pattern, don't introduce a lone override).
   - Seed in `_fillFrom` after the notes line (`:129`):
     `_checklist.text = r.checklist ?? '';`
   - Save in the `Reminder(...)` literal beside `notes:` (`:190`):
     ```dart
     checklist: _checklist.text.trim().isEmpty ? null : _checklist.text.trim(),
     ```
   - Render a multi-line field directly under the notes `TextField`
     (`:305-314`), inside the same borderless title+notes `Column`:
     ```dart
     TextField(
       controller: _checklist,
       maxLines: null,
       keyboardType: TextInputType.multiline,
       style: body(14, FontWeight.w400, t.ink2, height: 1.5),
       decoration: InputDecoration(
         hintText: 'Checklist — one item per line (optional)',
         hintStyle: body(14, FontWeight.w400, t.ink3),
         border: InputBorder.none,
       ),
     ),
     ```
     // ponytail: a plain multi-line textarea, not a per-row add/remove editor
     // with reorder handles. One-item-per-line is the classic lazy checklist
     // input; the items render *as* a checklist on detail + ring. Add a
     // structured editor only if users ask for reordering or inline delete.

4. **Detail screen (`reminder_detail_screen.dart`).** In the `data:` builder, near
   `next5`/`next` (`:76-79`), compute once:
   `final checklist = checklistItems(r.checklist);` (import `checklistItems` — the
   file already imports `recurrence.dart`, `:8`). Insert a card right after the
   `NOTES` card (after `:205`):
   ```dart
   if (checklist.isNotEmpty)
     Padding(
       padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
       child: TkCard(
         padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
         child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
           Text('CHECKLIST', style: body(10, FontWeight.w600, t.ink3, spacing: 1)),
           const SizedBox(height: 10),
           for (final item in checklist)
             Padding(
               padding: const EdgeInsets.only(bottom: 8),
               child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                 Icon(Icons.check_circle_outline, size: 17, color: t.ink3),
                 const SizedBox(width: 10),
                 Expanded(child: Text(item,
                     style: body(14, FontWeight.w400, t.ink, height: 1.4))),
               ]),
             ),
         ]),
       ),
     ),
   ```
   // ponytail: detail is a read-only preview — the icons are static, no toggle.
   // The check-off interaction lives only where it's actionable (the ring).

5. **Ring screen (`alarm_screen.dart`).**
   - State, next to `_notes` (`:36`):
     ```dart
     // The reminder's checklist items, from the same getById as notes/soundKey.
     // Display-only at ring time; check-off is the ephemeral _checked set below.
     List<String> _checklist = const [];
     // Which items the user has ticked this ring only — never persisted. A new
     // occurrence (or a re-ring after snooze) starts fresh, unticked.
     final _checked = <int>{};
     ```
   - Set in the existing `getById().then` `setState` (`:74-77`), alongside
     `_notes` (import `checklistItems` from `../domain/recurrence.dart`):
     ```dart
     _notes = r?.notes;
     _checklist = checklistItems(r?.checklist);
     ```
     // ponytail: same row, same await, same setState — free. No second read.
   - Render just after the notes block (after `:201`), before
     `SizedBox(height: 18)` (`:202`):
     ```dart
     if (_checklist.isNotEmpty) ...[
       const SizedBox(height: 14),
       for (var i = 0; i < _checklist.length; i++)
         GestureDetector(
           behavior: HitTestBehavior.opaque,
           onTap: () => setState(() =>
               _checked.contains(i) ? _checked.remove(i) : _checked.add(i)),
           child: Padding(
             padding: const EdgeInsets.symmetric(vertical: 4),
             child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
               Icon(
                   _checked.contains(i)
                       ? Icons.check_circle
                       : Icons.radio_button_unchecked,
                   size: 18, color: heroSub),
               const SizedBox(width: 8),
               Flexible(
                 child: Text(_checklist[i],
                     textAlign: TextAlign.center,
                     style: body(15, FontWeight.w400, heroSub, height: 1.3).copyWith(
                         decoration: _checked.contains(i)
                             ? TextDecoration.lineThrough
                             : null)),
               ),
             ]),
           ),
         ),
     ],
     ```
     The `...[ ]` spread means an empty checklist adds no widget and no gap — the
     title/notes flow straight into the clock as today. The whole body already
     scrolls (plan 13), so a long list can never push Snooze/Dismiss off screen.
     `heroSub` is the ring's muted-on-dark token (same as notes); `w400` reads as
     secondary against the `w800` title.
     // ponytail: check-off is ephemeral — a local Set that dies with the screen,
     // NOT a per-occurrence store. A recurring "take meds" checklist *should*
     // start unticked every fire, so persisting adds a column/occurrence-key and
     // cross-isolate write for zero benefit. Ceiling: if a user genuinely needs
     // ticks to survive snooze/dismiss within one occurrence, add a per-fire
     // store then — display-only + ephemeral tick is the right default now.

## Done when

- `test/checklist_test.dart` (new) passes, covering:
  - **`checklistItems()` unit:** `null` and `''` → `[]`; `'Pill A\nPill B'` →
    `['Pill A', 'Pill B']`; surrounding spaces trimmed and blank lines dropped
    (`'  A \n\n B \n'` → `['A', 'B']`).
  - **DB round-trip (proves the column/migration):** an
    `AppDatabase.forTesting(NativeDatabase.memory())` (mirror
    `database_default_test.dart`) — insert a `RemindersCompanion.insert(...)`
    with `checklist: const Value('Pill A\nPill B')`, read back via `getById`,
    expect the stored string; insert another with no `checklist`, expect `null`.
  - **add/edit persistence:** mirror `add_edit_test.dart`'s `_FakeRepo`
    (`getById` seed + `save` capture). Seed a reminder with
    `checklist: 'Pill A\nPill B'`, open `/edit`, assert the field shows the two
    lines; edit + Save → `saved.checklist` round-trips. A create-mode save with a
    blank checklist field → `saved.checklist` is `null` (the trim-to-null guard).
  - **Ring render + ephemeral tick:** mirror the `alarm_notes_test.dart` /
    `alarm_challenge_test.dart` harness (`_FakeRepo.getById` returns a fabricated
    `Reminder` with `checklist: 'Pill A\nPill B'`, the `takna/settings` channel
    stub, the `_pump` that flushes the 2s timer then `pump()`s). After the pump:
    both items render; tapping `find.text('Pill A')` toggles it (the row's
    `Icons.radio_button_unchecked` becomes `Icons.check_circle` / the `Text`
    gains `TextDecoration.lineThrough`); a second tap clears it.
  - **SAFETY with a checklist present:** the `'Snooze 5 min'` and `'Dismiss'`
    controls stay `findsOneWidget`, and tapping `'Snooze 5 min'` still records
    `snooze('rid', 5)` — the checklist never gates the controls.
  - **No checklist → nothing extra:** `checklist: null` → `find.text('Pill A')`
    is `findsNothing`, the ring still shows `'Take pills'` and both controls.
- `flutter analyze` clean.
- Existing suites still green — `test/backup_test.dart` (nullable column, no
  envelope change), `test/database_default_test.dart`, `test/alarm_notes_test.dart`,
  `test/alarm_challenge_test.dart`, `test/add_edit_test.dart` (their `Reminder(...)`
  literals and companions omit `checklist` and stay valid).
- [ ] Manual (device/emulator): edit a meds reminder, type three items one per
  line in the Checklist field → Save. Detail screen shows a CHECKLIST card with
  the three items. Let it ring full-screen → the three items show muted under the
  title (below any notes); tap items to strike them through; snooze/dismiss stay
  reachable. Dismiss, let it ring again (or snooze) → the list is back unticked
  (ephemeral, as designed).
- [ ] Manual: a reminder with **no** checklist looks exactly as before on detail
  and on the ring (no empty card, no gap).
- [ ] Manual: export a backup, wipe, restore → the checklist survives; restore an
  **old** backup made before this plan → it loads with no checklist and no error.

## Out of scope

- **A structured per-row checklist editor** (add/remove buttons, drag-reorder,
  per-item checkboxes in add/edit) — a plain one-item-per-line textarea; items
  render as a checklist on detail + ring.
- **Persisting per-occurrence check-off state** — ring ticks are ephemeral and
  reset every fire; no new column/table for done-flags. (Named ceiling in the
  ring `// ponytail:` note.)
- **A child `ChecklistItems` table, JSON encoding, or per-item metadata** (due
  time, notes, sort key) — one newline-delimited text column.
- **Ticking a checklist item as a way to snooze/dismiss, or gating Dismiss on
  completing the list** — the checklist is a memory aid, never a gate (that's the
  dismiss challenge, plan 13).
- **Speaking checklist items via TTS** — plan 14/20 speak the title only;
  unchanged.
- **Showing the checklist in the scheduled notification body or the home
  card/widget** — those keep the title/notes they show today.
- **A backup envelope bump** — the new column is nullable, so `backupVersion`
  stays 1 and old exports restore unchanged.
