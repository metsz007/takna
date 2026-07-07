---
status: in-progress
verified-by:
  - test/multi_select_home_test.dart
---

# Plan 30 — Multi-select mode on the home list

**Outcome:** Long-pressing a reminder card on Home enters a selection mode:
checkmarks replace the row icons, a contextual bar pins to the top of the
screen showing the selected count with an exit (X), and two batch actions —
**Delete** and **Pause/Resume** — apply to every selected reminder at once.
Every mutation routes through `ReminderRepository` (UI never touches the DB),
which reconciles the OS queue after — exactly the one-directional flow the rest
of the app uses. Not in selection mode, Home looks and behaves precisely as it
does today: tap a row → detail, toggle → enable/disable, FAB → add.

## Prereq

None new. Plan 08 (`tagFilterProvider`, the existing transient-home-state
pattern this copies), plan 15 (`_PauseBanner`, the render-nothing-when-inactive
bar idiom this copies), and plan 03 (`importAll` — the repository's existing
"loop DB writes, one reconcile" pattern the two batch methods mirror) are all
done. No schema/DB change, no new dependency, no scheduler/notification change.
No `plans/00-overview.md` exists, so no table to update.

## What already exists (traced)

- **The transient-home-state pattern to copy.**
  `home_screen.dart:22-23` — `tagFilterProvider = StateProvider<String?>((ref)
  => null)`, a top-level `StateProvider`, not persisted ("reopening shows All").
  Selection is the same shape of state: a top-level `StateProvider<Set<String>>`
  of selected reminder ids, empty = normal mode. `_TagChips` already mutates it
  with `ref.read(tagFilterProvider.notifier).state = value`
  (`home_screen.dart:249`) — the write idiom the selection toggles reuse.
- **The render-nothing-when-inactive bar to copy.** `_PauseBanner`
  (`home_screen.dart:332-372`) is a `ConsumerWidget` that returns
  `const SizedBox.shrink()` when there's nothing to show
  (`home_screen.dart:339`) and otherwise renders an accent bar with an inline
  action. The contextual selection bar is the same idiom: a `ConsumerWidget`
  that watches the selection set, shrinks to nothing when empty, else shows the
  count + actions.
- **The row that gets long-press + checkmark.** `_ReminderRow`
  (`home_screen.dart:453-498`) is a `ConsumerWidget` wrapping a `TkCard` whose
  `onTap` is `context.push('/detail/${reminder.id}')`
  (`home_screen.dart:469`). Its leading widget is a `TkIconBox`
  (`home_screen.dart:472`); its trailing widget is a `TkToggle` calling
  `setEnabled` (`home_screen.dart:491-494`). Selection mode swaps the tap
  target, the leading icon, and hides the toggle — all inside this one widget.
- **`TkCard` has no long-press yet.** `TkCard`
  (`core/theme/widgets.dart:82-108`) wraps its child in a single `GestureDetector`
  with only `onTap` (`widgets.dart:94`). It needs an optional `onLongPress`
  forwarded to that same `GestureDetector` — one field, one line.
- **The batch-write pattern already in the repository.** `importAll`
  (`reminder_repository.dart:115-120`) loops `await _db.upsert(r)` over many rows
  then runs a **single** `_scheduler.reconcile()` at the end — "reconcile is
  idempotent, so once at the end is correct and cheap." The two batch methods
  copy this exactly (loop the DB write, reconcile once) instead of looping the
  single-item `delete`/`setEnabled`, each of which reconciles per call.
  `setEnabled` (`reminder_repository.dart:40-45`) shows the read-modify-upsert
  for one row; the batch version does the same per id before the lone reconcile.
- **The delete-confirm dialog to copy.** `reminder_detail_screen.dart:98-111` —
  a `showDialog<bool>` returning an `AlertDialog` with Cancel/Delete. Batch
  delete reuses this shape (destructive + irreversible + now N-at-once → a
  confirm is mandatory, not optional laziness).
- **The widget-test harness to copy.** `test/detail_snooze_test.dart:19-78` —
  a `_FakeRepo extends ReminderRepository` overriding `watchAll`/`getById`,
  pumped inside a `ProviderScope` with `reminderRepositoryProvider` and
  `databaseProvider` overridden, a `GoRouter`, `pump()` + `pump(1s)` to resolve
  the stream (never `pumpAndSettle`). The new test copies this, overriding the
  fake's `deleteMany`/`setEnabledMany` to record calls.

## Context (files this touches)

- `lib/features/reminders/presentation/screens/home_screen.dart` — add the
  `homeSelectionProvider`; add long-press + selection-aware tap/checkmark/hide-
  toggle to `_ReminderRow`; add a `_SelectionBar` (copying `_PauseBanner`);
  pin it above the list and gate the FAB in `HomeScreen.build`.
- `lib/features/reminders/data/reminder_repository.dart` — add `deleteMany`
  and `setEnabledMany`, mirroring `importAll`.
- `lib/core/theme/widgets.dart` — add an optional `onLongPress` to `TkCard`.
- `test/multi_select_home_test.dart` — **new**; copies the `detail_snooze_test`
  harness.

No scheduler, notification-service, DB-schema, router, settings, or detail-
screen change.

## Steps

1. **Selection state (`home_screen.dart`).** Next to `tagFilterProvider`
   (line 23), add:
   ```dart
   /// Transient home selection: ids of reminders picked in multi-select mode.
   /// Empty = normal mode (no separate bool). Not persisted — same as
   /// tagFilterProvider. Assign a NEW set to trigger a rebuild (mutating in
   /// place won't notify).
   final homeSelectionProvider = StateProvider<Set<String>>((ref) => {});
   ```
   // ponytail: empty-set == "not in selection mode" — deselecting the last row
   // just empties the set and the bar/checkmarks vanish. A separate `bool
   // selecting` would let you sit in an empty selection mode; nobody asked for
   // that, and it's the standard Android behavior to exit at zero.

2. **`onLongPress` on `TkCard` (`widgets.dart`).** Add the field and forward it:
   ```dart
   final VoidCallback? onLongPress;
   // ...in build(): GestureDetector(onTap: onTap, onLongPress: onLongPress, ...)
   ```
   One optional param, null for every existing caller — no behavior change
   anywhere else.

3. **Selection-aware `_ReminderRow` (`home_screen.dart:453-498`).** Watch the
   set, derive this row's state, and branch tap/leading/trailing:
   ```dart
   final selection = ref.watch(homeSelectionProvider);
   final selecting = selection.isNotEmpty;
   final selected = selection.contains(reminder.id);
   void toggleSel() => ref.read(homeSelectionProvider.notifier).state =
       {...selection}..(selected ? remove : add)(reminder.id); // new set
   ```
   - `TkCard.onTap`: `selecting ? toggleSel : () => context.push('/detail/...')`.
   - `TkCard.onLongPress`: `selecting ? null : toggleSel` (long-press enters
     mode by selecting this row; once in mode, tap is enough).
   - **Leading:** when `selected`, render a filled accent check circle
     (`t.accent` bg, `Icons.check` in `onAccent`, same 38px box as `TkIconBox`)
     instead of the `TkIconBox`.
   - **Trailing:** when `selecting`, omit the `TkToggle` (a toggle competing
     with row-selection taps is the confusing part — hide it while selecting).
   ```dart
   // ponytail: assign a fresh {...set} — StateProvider only notifies on a new
   // reference. In-place add/remove is the classic riverpod no-rebuild trap.
   ```

4. **Contextual bar `_SelectionBar` (`home_screen.dart`, copy `_PauseBanner`).**
   A `ConsumerWidget`:
   ```dart
   final sel = ref.watch(homeSelectionProvider);
   if (sel.isEmpty) return const SizedBox.shrink();      // same as _PauseBanner
   final all = ref.watch(remindersStreamProvider).value ?? const [];
   final chosen = [for (final r in all) if (sel.contains(r.id)) r];
   final allEnabled = chosen.isNotEmpty && chosen.every((r) => r.isEnabled);
   ```
   Row (accent surface like `_PauseBanner`): an X `TkIconButton` that clears the
   set (`state = {}`), `'${sel.length} selected'`, a spacer, then two actions:
   - **Pause/Resume:** label/icon from `allEnabled` — `allEnabled ? 'Pause'
     : 'Resume'`. On tap: `await repo.setEnabledMany(sel.toList(), !allEnabled)`
     then clear the set.
   - **Delete:** the `showDialog<bool>` confirm copied from the detail screen
     (title e.g. `'Delete ${sel.length} reminders?'`); on confirm
     `await repo.deleteMany(sel.toList())` then clear the set.
   ```dart
   // ponytail: Pause/Resume is ONE button, not two. Rule: every selected
   // reminder enabled → "Pause" (disable all); any already off → "Resume"
   // (enable all). Predictable single action; per-row mixed toggling is what
   // the toggle in the row already does one at a time.
   ```
   // ponytail: `chosen` is derived from the live stream each build — selection
   // holds ids, so a deleted/edited row can't leave stale reminder objects in
   // the bar.

5. **Pin the bar + gate the FAB (`HomeScreen.build`, lines 77-107).** Wrap the
   body so the bar sits above the (unchanged) `reminders.when(...)` and doesn't
   scroll with the list; hide the add-FAB while selecting:
   ```dart
   body: SafeArea(
     bottom: false,
     child: Column(children: [
       const _SelectionBar(),                 // shrinks to nothing when empty
       Expanded(child: reminders.when(/* unchanged */)),
     ]),
   ),
   floatingActionButton:
       ref.watch(homeSelectionProvider).isEmpty ? /* existing FAB */ : null,
   ```
   // ponytail: the FAB is "add a reminder" — meaningless mid-selection, so it's
   // gated off rather than left to float uselessly over the contextual bar.

6. **Batch repository methods (`reminder_repository.dart`, copy `importAll`).**
   ```dart
   /// Deletes many reminders in one pass, then a single reconcile (idempotent —
   /// once at the end is correct and cheap, same as importAll).
   Future<void> deleteMany(List<String> ids) async {
     for (final id in ids) { await _db.deleteById(id); }
     await _scheduler.reconcile();
   }

   /// Enables/disables many reminders, then one reconcile.
   Future<void> setEnabledMany(List<String> ids, bool enabled) async {
     for (final id in ids) {
       final r = await _db.getById(id);
       if (r == null) continue;
       await _db.upsert(r.copyWith(isEnabled: enabled, updatedAt: DateTime.now()));
     }
     await _scheduler.reconcile();
   }
   ```
   // ponytail: one reconcile for the whole batch, not per id. Looping the
   // existing single `delete`/`setEnabled` would fire N full reconciles for one
   // user action — importAll already established loop-writes-then-one-reconcile
   // as the batch pattern here.

## Done when

- `test/multi_select_home_test.dart` (new) passes. It copies the
  `detail_snooze_test` harness — a `_FakeRepo extends ReminderRepository`
  overriding `watchAll` to `Stream.value([...])` of a few `Reminder`s and
  recording `deleteMany`/`setEnabledMany` args, pumped in a `ProviderScope`
  overriding `reminderRepositoryProvider` + `databaseProvider`, with a
  `GoRouter` whose `/detail/:id` route is a `SizedBox` sentinel, and
  `pump()`+`pump(1s)` to resolve the stream. Cases:
  - **Long-press enters selection mode:** `longPress` a row → the contextual bar
    appears (`find.text('1 selected')` `findsOneWidget`) and the row shows a
    check (`find.byIcon(Icons.check)` `findsOneWidget`).
  - **Tap in selection mode toggles, not navigates:** with mode active, tap a
    second row → `find.text('2 selected')`; the `/detail` sentinel is never
    shown (`find.byType(SizedBox)`-based route check absent) — proving tap
    selected instead of pushing detail.
  - **Deselecting the last row exits:** long-press then tap the same row → bar
    gone (`find.textContaining('selected')` `findsNothing`), toggle back
    (`find.byType(TkToggle)` `findsWidgets`).
  - **Batch pause routes through the repo:** select two enabled reminders, tap
    Pause → `_FakeRepo` recorded `setEnabledMany([id1, id2], false)` once, and
    the bar cleared.
  - **Batch resume when any is disabled:** select one enabled + one disabled →
    the action reads "Resume"; tapping records `setEnabledMany(ids, true)`.
  - **Batch delete confirms then routes:** select two, tap Delete → the confirm
    `AlertDialog` shows; tapping its Delete records `deleteMany([id1, id2])`
    once and clears the bar; tapping Cancel records **no** call.
- `flutter analyze` clean.
- Existing home/tag suites still green — `test/tags_test.dart`,
  `test/quick_timer_test.dart` (all additive; a fresh `homeSelectionProvider`
  starts empty so nothing renders differently, and `TkCard`'s new `onLongPress`
  is null for every current caller).
- [ ] Manual (device/emulator): long-press a card → checkmark + top bar with
  count; tap more cards → count climbs, checkmarks appear, the FAB disappears.
  Tap Pause → all selected reminders show disabled toggles and the bar clears.
  Re-select a mix → button reads Resume → tap → all enabled. Select some → tap
  Delete → confirm → they vanish from the list. Tap X → mode exits, normal Home
  returns (tap navigates to detail again). Deselect down to zero → mode exits on
  its own.

## Out of scope

- **Select-all / range-select / a "0 selected" idle mode** — long-press to start,
  tap to add/remove, empty exits. No header "select all" affordance.
- **Batch edit, duplicate, tag, move, snooze, or export** — actions are Delete
  and Pause/Resume only, as scoped.
- **Undo/snackbar for batch delete** — the confirm dialog is the guard;
  single-delete has no undo today either.
- **Clearing selection when the tag filter changes** — selection holds ids and
  survives a filter change; checkmarks simply show on whichever selected rows are
  currently visible. A polish refinement, not required for the feature.
- **A reusable multi-select framework / mixin** — one screen, inline state; no
  abstraction until a second list needs it.
- **iOS-specific selection chrome** — Android-only app (per project memory);
  standard Material long-press/contextual-bar is the whole surface.
- **Any schema/DB change, new dependency, or scheduler/notification change** —
  batch methods reuse existing DB ops and a single `reconcile()`.
