---
status: in-progress
verified-by:
  - test/chain_visibility_test.dart
---

# Plan 38 — Chain visibility on the detail screen (both directions)

**Outcome:** Plan 36's reminder chaining is invisible today — you set "when
*Wake up* is dismissed, ring *Take meds* 5 min later" in the add/edit form, but
neither reminder's detail screen shows the link, so a user has no way to see the
routine they built or why a reminder fired unexpectedly. This plan makes the
chain **visible on both detail screens, display-only**:

- **On the source X** — a "WHEN DISMISSED" card reading *"Arms &lt;Y title&gt;
  after N min"*, where `N = r.chainDelayMinutes ?? 5` (the exact arming default
  in `setDismissedUntil`).
- **On the target Y** — a muted reverse hint *"Armed by &lt;X title&gt;"*, found
  by scanning the already-watched reminders list for rows whose
  `chainedReminderId == this id`.

Both render **nothing** on no-chain, self-chain, or a stale/deleted target id —
mirroring the exact guards in `setDismissedUntil`. Titles resolve from the
reminders list the app already streams (`remindersStreamProvider`), so there is
**zero new read path**: no new provider, no repository method, no DB query, no
schema/scheduler/repository change.

## Prereq

None new. Plan 36 (reminder chaining) is **done** — the `chainedReminderId` /
`chainDelayMinutes` columns and the `setDismissedUntil` arming logic already
exist (`database.dart:59-64`, `167-188`). This plan only *reads* them. No schema
bump, no new dependency, no `build_runner` run (no column added).

## What already exists (traced)

- **The detail screen already resolves its reminder in one place.**
  `reminder_detail_screen.dart:61` — `ref.watch(reminderByIdProvider(reminderId))`,
  then the `data: (r)` builder at line 73 has the full `Reminder` row `r`, which
  already carries `r.chainedReminderId` and `r.chainDelayMinutes` (drift columns,
  `database.dart:63-64`). The forward card needs no extra read for X's *own*
  chain config — it's already on `r`.
- **The card idiom to mirror — the NOTES card.**
  `reminder_detail_screen.dart:195-206`: a `if (r.notes != null)` guard wrapping
  a `Padding` → `TkCard` (`padding: fromLTRB(16,15,16,15)`) with a
  `Text('NOTES', body(10, w600, t.ink3, spacing: 1))` eyebrow, a `SizedBox(7)`,
  then the body `Text`. The CHECKLIST card just below (lines 210-230) is the same
  shape. The WHEN DISMISSED card copies this idiom verbatim (label + one body
  line), placed in the same run of cards.
- **The muted one-line idiom to mirror — the "Last fired" line.**
  `reminder_detail_screen.dart:182-194`: a spread that renders a single muted
  `Text(..., body(13, w500, t.ink3))` in a `Padding(fromLTRB(24,12,24,0))`, or an
  empty list when there's nothing to show. The reverse "Armed by X" hint copies
  this exact shape — a light line, not a full card, because it's provenance, not
  config the user set here.
- **The watched reminders list is a shared, already-open stream.**
  `providers.dart:22-23` — `remindersStreamProvider` = `repo.watchAll()`, the
  single list the whole app reads (home, add/edit's tag + chain-target pickers).
  `reminderByIdProvider` (`providers.dart:25-29`) *already* `ref.watch`es it to
  refresh on change, so the detail screen is effectively downstream of it
  already. Watching it directly here adds **no new query** — it's the same
  broadcast stream. Precedent: the add/edit chain-target picker (plan 36, step 3)
  builds its candidate list off this very provider. `Reminder.title` is the field
  to resolve both directions.
- **The guards to mirror live in `setDismissedUntil`.**
  `database.dart:167-188`: arming no-ops when `chainedReminderId == null`, when
  `targetId == id` (self), and when the target row is missing (deleted); the
  delay is `(src.chainDelayMinutes ?? 5).clamp(1, 720)`. The forward card's
  render condition and its "N min" value are the display twins of those exact
  rules — `?? 5` for the number, render-nothing for each no-op case. If the card
  ever showed a link the arming logic would silently drop, the UI would be
  lying (CLAUDE.md: never claim behavior it hasn't verified).

## Context (files this touches)

- `lib/features/reminders/presentation/screens/reminder_detail_screen.dart` —
  in the `data: (r)` builder, read the shared list once
  (`ref.watch(remindersStreamProvider).value ?? const <Reminder>[]`), then render
  (a) a WHEN DISMISSED `TkCard` when X has a resolvable chain target, and (b) a
  muted "Armed by …" line when some watched row chains to this id. Both after the
  NOTES/CHECKLIST cards, before "Next 5 occurrences".
- `test/chain_visibility_test.dart` — **new**; a widget test off the
  `detail_snooze_test.dart` harness (a `_FakeRepo` whose `watchAll()` returns a
  multi-reminder list and whose `getById` returns the one under view).

**No change** to `database.dart`, `scheduler.dart`, `reminder_repository.dart`,
`providers.dart`, `add_edit_reminder_screen.dart`, or any `.g.dart` — this is a
pure read-and-render of columns and a stream that already exist.

## Steps

1. **Resolve the watched list once in the `data: (r)` builder**
   (`reminder_detail_screen.dart`, after line 74's null guard). Add:
   ```dart
   // The list the app already streams (providers.dart:22) — home + add/edit's
   // pickers read the same one. reminderByIdProvider already watches it, so this
   // is not a new read path: no new provider, no DB query, no repository call.
   final all = ref.watch(remindersStreamProvider).value ?? const <Reminder>[];
   // Forward: the reminder X arms on dismiss (null / self / deleted → null →
   // renders nothing, mirroring setDismissedUntil's guards, database.dart:170-175).
   final chainTarget = (r.chainedReminderId == null || r.chainedReminderId == r.id)
       ? null
       : all.where((x) => x.id == r.chainedReminderId).firstOrNull;
   // Reverse: every watched reminder that arms THIS one on its dismiss.
   final armedBy = [for (final x in all) if (x.chainedReminderId == r.id) x];
   ```
   // ponytail: `.firstOrNull` (dart:collection extension, already available via
   // Flutter's collection re-export) over a try/catch or `.isEmpty ? null`. A
   // stale id simply yields null — same inert outcome as the DB's missing-target
   // no-op, no cleanup needed.

2. **Forward card — "WHEN DISMISSED"** — insert after the CHECKLIST card
   (`reminder_detail_screen.dart:230`, before the "Next 5 occurrences" header at
   231). Copy the NOTES card idiom:
   ```dart
   if (chainTarget != null)
     Padding(
       padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
       child: TkCard(
         padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
         child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
           Text('WHEN DISMISSED', style: body(10, FontWeight.w600, t.ink3, spacing: 1)),
           const SizedBox(height: 7),
           Row(children: [
             Icon(Icons.link, size: 16, color: t.ink3),
             const SizedBox(width: 8),
             Expanded(
               child: Text(
                 'Arms ${chainTarget.title} after '
                 '${r.chainDelayMinutes ?? 5} min',
                 style: body(14, FontWeight.w400, t.ink, height: 1.4)),
             ),
           ]),
         ]),
       ),
     ),
   ```
   // ponytail: `r.chainDelayMinutes ?? 5` is the display twin of the arming
   // default (database.dart:176). Not re-applying the `.clamp(1, 720)` — the
   // picker only ever writes 5/10/15/30 (plan 36 step 3), so a clamp here would
   // guard input that can't occur. Display-only: no tap, no navigation to Y (the
   // link is config the user already set in edit; this just surfaces it).

3. **Reverse hint — "Armed by …"** — a muted line, mirroring the "Last fired"
   spread (`reminder_detail_screen.dart:182-194`). Place it just below the
   forward card (or standalone when X has no forward chain of its own):
   ```dart
   if (armedBy.isNotEmpty)
     Padding(
       padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
       child: Text(
         armedBy.length == 1
             ? 'Armed by ${armedBy.first.title}'
             : 'Armed by ${armedBy.first.title} and ${armedBy.length - 1} more',
         style: body(13, FontWeight.w500, t.ink3)),
     ),
   ```
   // ponytail: a plain muted line, not another TkCard — this is provenance
   // ("something else triggers me"), not config set on this screen, so it reads
   // like "Last fired" not like NOTES. Multiple sources collapse to
   // "X and N more" rather than a list; a one-to-many chain is rare and the full
   // roster isn't worth the vertical space. Upgrade to a wrap of chips only if
   // users actually build fan-in routines.

## Done when

- `test/chain_visibility_test.dart` (new) passes. Harness copied from
  `detail_snooze_test.dart` — a `_FakeRepo` extending `ReminderRepository` whose
  `getById(id)` returns the reminder under view and whose `watchAll()` returns a
  `Stream.value([...])` of the whole cast, an in-memory `databaseProvider`
  override for `lastFiredProvider`, the `GoRouter` with `/detail/:id` +
  `/edit/:id`, and the `pump()` + `pump(1s)` flush (no `pumpAndSettle`). Seed X
  (`id:'x', title:'Wake up', chainedReminderId:'y', chainDelayMinutes:10`) and Y
  (`id:'y', title:'Take meds'`, no chain). Cases:
  - **Forward card on the source.** View `/detail/x` →
    `find.text('WHEN DISMISSED')` is `findsOneWidget` and
    `find.textContaining('Arms Take meds after 10 min')` is `findsOneWidget`.
  - **Default delay when null.** X with `chainDelayMinutes: null` → the card
    reads `'Arms Take meds after 5 min'` (the `?? 5`).
  - **Reverse hint on the target.** View `/detail/y` →
    `find.text('Armed by Wake up')` is `findsOneWidget`, and Y shows **no**
    'WHEN DISMISSED' card (`find.text('WHEN DISMISSED')` is `findsNothing`).
  - **No chain → nothing.** A lone reminder Z (`chainedReminderId: null`, nothing
    points at it) → both `find.text('WHEN DISMISSED')` and
    `find.textContaining('Armed by')` are `findsNothing`; the screen still shows
    its title and NEXT ALARM (fail-safe: unchanged screen).
  - **Stale target → nothing.** X chains to `'ghost'` (not in the list) → no
    'WHEN DISMISSED' card (the `firstOrNull` yields null, mirroring the DB
    missing-target no-op), and the screen renders without throwing.
  - **Self-chain → nothing.** X with `chainedReminderId: 'x'` → no card (the
    `== r.id` guard), matching `setDismissedUntil`'s self no-op.
- `flutter analyze` clean.
- Existing suites green — especially `test/detail_snooze_test.dart` (its seed has
  no chain and its `watchAll()` returns `[seed]`, so both new blocks render
  nothing and the screen is unchanged) and `test/chain_test.dart` (the arming
  mechanism is untouched — this plan only reads its columns).
- [ ] Manual (device/emulator): create *Take meds* (daily). Create *Wake up* and
  set **When dismissed → Take meds, 10 min**. Open *Wake up*'s detail → a
  "WHEN DISMISSED" card reads *"Arms Take meds after 10 min"*. Open *Take meds*'
  detail → a muted *"Armed by Wake up"* line, and no WHEN DISMISSED card.
- [ ] Manual: delete *Take meds*, reopen *Wake up*'s detail → the WHEN DISMISSED
  card is gone (stale target), nothing crashes. Clear *Wake up*'s chain in edit →
  card gone. A reminder with no chain in either direction shows neither element.

## Out of scope

- **Fire-time provenance** — a "chained from X" badge on the ring screen or in
  the missed-alarm inbox / history, so a chained fire announces *why* it rang.
  That needs schema (the fire itself is an anonymous `snoozedUntil`; nothing
  records which dismissal armed it — `database.dart:176-177`). Trigger to pursue:
  users still get confused by a chained reminder ringing "out of nowhere" even
  after this display-only surfacing. // ponytail: this plan makes the *config*
  visible on both detail screens; provenance on the *fire* is a separate,
  schema-touching plan — don't fold them.
- **Tapping the link to navigate to the other reminder.** Display-only; the link
  is edited in the add/edit form, not here.
- **A full list of every source in a fan-in chain** — collapsed to "X and N
  more" (one-to-many is rare; a chip wrap is unearned today).
- **Any schema, scheduler, repository, provider, or add/edit change** — this is a
  pure read of columns and a stream that already exist. No `build_runner`.
