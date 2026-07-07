---
status: in-progress
verified-by:
  - test/chain_test.dart
---

# Plan 36 — Reminder chaining (arm the next step on dismiss)

**Outcome:** A reminder can name another reminder to arm N minutes after it is
dismissed — "when *Wake up* is dismissed, ring *Take meds* 5 minutes later" —
so a morning-routine sequence advances one step per dismissal. Chaining reuses
the existing snooze one-off (a future `snoozedUntil` the scheduler already
rebuilds every reconcile), so **the scheduler needs no change** and the chain
fire survives reboot for free. A reminder with no chain behaves exactly as
today.

## Prereq

- Plan 05 / 06 (snooze + dismiss persistence) are done — this plan rides their
  columns and choke points. `snoozedUntil` is the one-off fire mechanism we
  reuse; `dismissedUntil` (set on every dismiss, both paths) is the single hook
  we hang arming on.
- Plan 21 (templates) is done — the target picker must exclude templates.
- No new dependency. One schema bump (14 → 15), two new nullable columns.

## What already exists (traced)

- **Both dismiss paths converge on one DB call.** In-app dismiss
  (`alarm_screen.dart:123`) → `repository.dismiss(id)`
  (`reminder_repository.dart:35-38`) → `_db.setDismissedUntil(id, now)` +
  `reconcile()`. Shade / dead-app dismiss →
  `handleNotificationAction('dismiss', …)`
  (`notification_service.dart:113-119`) → `db.setDismissedUntil(p.reminderId,
  now)` + `Scheduler(db, service).reconcile()`. **Both** route through
  `AppDatabase.setDismissedUntil` (`database.dart:142-144`), and **both**
  reconcile right after. That is the single shared choke point — arm the chain
  there and both the app and the background isolate get it with one edit
  (ponytail: one guard in the shared function, not one in every caller).
- **Snooze is already a reboot-durable one-off.** The scheduler pre-queues a
  pending snooze verbatim: `scheduler.dart:86-89` —
  `if (snooze != null && snooze.isAfter(floor)) occurrences.add((r: r, fireAt:
  snooze, headsUp: false));`. `snoozedUntil` is a DB column, so
  `reconcile()` re-derives that fire on every app open / change / reboot-then-open
  (`database.dart:18`, `setSnoozedUntil` at `138-140`). Arming Y = writing
  `Y.snoozedUntil = now + delay`. Nothing else. **No scheduler edit.**
- **A pending snooze keeps a would-be-disabled reminder alive.** The
  fired-one-time auto-disable guard (`scheduler.dart:67-79`) explicitly spares a
  reminder whose `snoozedUntil` is still in the future
  (`… && (r.snoozedUntil == null || r.snoozedUntil!.isBefore(now))`). So arming a
  recurring Y just adds one fire; arming a not-yet-disabled Y keeps it alive to
  fire. The one gap: a one-time Y that already fired is `isEnabled == false`, and
  `getEnabled()` (`database.dart:127-128`) filters it out — a disabled target
  stays silent. Documented below; recurring targets are the honest fit.
- **The add/edit form already watches the reminder list.** `build` reads
  `ref.watch(remindersStreamProvider).value ?? []` for tag suggestions
  (`add_edit_reminder_screen.dart:259-262`) — the target picker reuses that same
  watched list (minus self and templates), no new provider.
- **New columns ride backup for free.** `encodeBackup`/`decodeBackup` go through
  drift `toJson`/`fromJson` (`backup_test.dart:71`), and `fromJson` tolerates
  missing keys — an old backup with no chain columns decodes to `null`
  (`backup_test.dart:74-84`, the pre-schema-10 test proves the pattern). The
  existing round-trip test leaves the new fields null, so it stays green.

## Context (files this touches)

- `lib/core/database/database.dart` — two columns on `Reminders`
  (`chainedReminderId`, `chainDelayMinutes`); `schemaVersion` 14 → 15 + one
  migration line; fold chain-arming into `setDismissedUntil`.
- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  two state fields, load in `_fillFrom`, write in `_save`, one "Chain" `TkCard`
  with a target picker + delay segmented control.
- `test/chain_test.dart` — **new**, the mechanism proof.
- `lib/core/database/database.g.dart` — regenerated (`build_runner`), not
  hand-edited.

**No change** to `scheduler.dart`, `reminder_repository.dart`,
`notification_service.dart`, or `alarm_screen.dart` — the whole point of reusing
`setDismissedUntil` + `snoozedUntil` is that those paths already do the right
thing.

## Steps

1. **Schema (`database.dart`).** After `dismissedUntil` (line 49), add:
   ```dart
   // Chaining: when this reminder is dismissed, arm chainedReminderId to ring
   // chainDelayMinutes later (see setDismissedUntil). null id = no chain. Both
   // are user config, not derived — the chain *fire* is derived (a snoozedUntil),
   // this is the trigger rule the user set.
   TextColumn get chainedReminderId => text().nullable()();
   IntColumn get chainDelayMinutes => integer().nullable()();
   ```
   Bump `schemaVersion` to `15` (line 99). Add to `onUpgrade` (after line 119):
   ```dart
   if (from < 15) {
     await m.addColumn(reminders, reminders.chainedReminderId);
     await m.addColumn(reminders, reminders.chainDelayMinutes);
   }
   ```

2. **Arm the chain inside `setDismissedUntil` (`database.dart:142-144`).** This
   is the single choke point both dismiss paths already hit. Turn it into an
   async body:
   ```dart
   Future<void> setDismissedUntil(String id, DateTime? until) async {
     await (update(reminders)..where((t) => t.id.equals(id)))
         .write(RemindersCompanion(dismissedUntil: Value(until)));
     if (until == null) return; // a clear, not a dismiss — never arms
     final src = await getById(id);
     final targetId = src?.chainedReminderId;
     if (targetId == null || targetId == id) return; // no chain / self → no-op
     final target = await getById(targetId);
     if (target == null) return; // chained reminder was deleted → no-op
     final delay = (src!.chainDelayMinutes ?? 5).clamp(1, 720);
     await setSnoozedUntil(targetId, until.add(Duration(minutes: delay)));
   }
   ```
   // ponytail: arming reuses `setSnoozedUntil` — the exact reboot-durable one-off
   // the scheduler already rebuilds (`scheduler.dart:86`). No new column, no new
   // scheduler branch. The caller reconciles right after (both dismiss paths do),
   // so the armed fire is scheduled in the same pass.
   // ponytail: no depth counter / cycle guard needed. Arming only *writes a future
   // snoozedUntil* — it never dismisses anything, so it cannot recurse. A chain
   // advances one hop per real human dismiss of a real ring; X→Y→X is a
   // user-driven ping-pong that stops the instant the user stops dismissing. The
   // `targetId == id` line kills the one trivial self-loop; that's the whole guard.

3. **Target picker + delay in the form (`add_edit_reminder_screen.dart`).** Add
   two state fields near `_headsUp` (line 59):
   ```dart
   // Chaining: id of the reminder to arm on dismiss (null = off) and how many
   // minutes after dismiss to ring it.
   String? _chainedId;
   int _chainDelay = 5;
   ```
   Load in `_fillFrom` (after line 147):
   ```dart
   // asCopy carries the chain too — a duplicated routine step keeps its link.
   _chainedId = r.chainedReminderId;
   _chainDelay = r.chainDelayMinutes ?? 5;
   ```
   Write into the `Reminder(...)` in `_save` (after `headsUpMinutes:`, line 205):
   ```dart
   chainedReminderId: _chainedId,
   chainDelayMinutes: _chainedId == null ? null : _chainDelay,
   ```
   Add a "Chain" `TkCard` after the Heads-up card (~line 590), matching the
   existing card idiom (icon `Icons.link`, title "When dismissed"). Its body:
   - a tappable row showing the chosen target's title (or "Nothing"), opening a
     bottom sheet / simple list of candidate reminders;
   - a `TkSegmented<int>` delay `[5, 10, 15, 30]` bound to `_chainDelay`, shown
     only when `_chainedId != null`;
   - a "None" option to clear (`_chainedId = null`).

   Candidate list — reuse the already-watched stream, exclude self and templates:
   ```dart
   final chainable = [
     for (final r in ref.watch(remindersStreamProvider).value ?? const <Reminder>[])
       if (!r.isTemplate && r.id != widget.reminderId) r
   ];
   ```
   // ponytail: reuse the list `build` already watches for tag suggestions
   // (line 259) — no new provider, no dedicated picker widget. A `showModalBottomSheet`
   // with a `ListView` of titles is enough; the recurrence sheet is the local
   // precedent for a modal that returns a value. Excluding self is the picker-side
   // half of the cycle guard (the DB `targetId == id` check is the belt).
   // ponytail: a stale link (target later deleted) is harmless — `setDismissedUntil`
   // no-ops on a missing target. No referential cleanup, no cascade.

4. **Regenerate drift.** `dart run build_runner build --delete-conflicting-outputs`
   to refresh `database.g.dart` for the two columns. Do not hand-edit it.

## Done when

- `test/chain_test.dart` (new) passes. Using an in-memory
  `AppDatabase.forTesting(NativeDatabase.memory())` (the `scheduler_test.dart`
  setup):
  - **Dismiss arms the target's snooze.** Insert X
    (`chainedReminderId: 'Y', chainDelayMinutes: 5`) and Y (enabled). Call
    `db.setDismissedUntil('X', t0)`. Assert `getById('Y')!.snoozedUntil` equals
    `t0 + 5 min` (± a second), and `getById('X')!.dismissedUntil == t0`.
  - **Default delay when null.** X with `chainDelayMinutes: null` → Y snoozed at
    `t0 + 5 min` (the `?? 5`).
  - **No chain → no arming.** X with `chainedReminderId: null` → Y's
    `snoozedUntil` stays null.
  - **Missing target is a no-op.** X chains to `'ghost'` (never inserted) →
    `setDismissedUntil('X', t0)` completes without throwing; X's
    `dismissedUntil` still set.
  - **Self-chain is a no-op.** X chains to `'X'` → its own `snoozedUntil`
    unchanged (the `targetId == id` guard).
  - **Clear never arms.** `setDismissedUntil('X', null)` leaves Y untouched.
  - **The armed fire is scheduled (scheduler untouched, still honors it).** After
    arming Y, run a real `Scheduler(db, notifications).reconcile()` (fake
    notifications recording `schedule` like `scheduler_test.dart`) and assert one
    scheduled fire lands at Y's `snoozedUntil` — proving the reuse works end to
    end with zero scheduler change.
- `flutter analyze` clean.
- Existing suites green — especially `test/alarm_dismiss_test.dart` (dismiss with
  no chain: arming no-ops, `dismissedUntil` still set), `test/scheduler_test.dart`
  (snooze-window behavior unchanged), and `test/backup_test.dart` (round trip:
  new columns default null, old backups decode with no chain).
- [ ] Manual (device/emulator): create *Take meds* (enabled, daily). Create
  *Wake up* and set its **When dismissed → Take meds, 5 min**. Let *Wake up*
  ring, dismiss it → *Take meds* rings ~5 min later (its hero/detail shows
  `SNOOZED` at dismiss-time + 5). Dismiss *Wake up* from the **notification
  shade** instead → same chain fires (background-isolate path).
- [ ] Manual: dismiss *Wake up*, then delete *Take meds* before it rings →
  nothing crashes, no orphan fire. Reboot after arming → *Take meds* still rings
  once the app is next opened (reconcile rebuilds the pending snooze).

## Out of scope

- **Re-enabling a disabled target on arm.** Arming only writes `snoozedUntil`; a
  target that is `isEnabled == false` (e.g. a one-time reminder that already
  fired and got auto-disabled) stays silent, because `getEnabled()` filters it.
  Use **enabled / recurring** reminders as chain targets. // ponytail: known
  ceiling — upgrade path is to also `setEnabled(targetId, true)` in the arm, but
  that would resurrect a *user*-disabled reminder (the schema can't tell "fired"
  from "toggled off"), so it stays off until asked.
- **A depth counter / graph cycle check.** Not needed — arming can't recurse
  (it never dismisses), so no runaway is possible; the self-chain no-op is the
  only guard. Multi-step routines (X→Y→Z) work naturally, one hop per dismiss.
- **Chaining a *snooze* (only dismiss triggers a chain).** A snooze means "not
  yet"; advancing the routine on snooze would be wrong.
- **Multiple targets per reminder, or per-occurrence chains.** One target, one
  delay, per reminder.
- **Referential integrity / cascade on delete.** A dangling `chainedReminderId`
  is inert (missing-target no-op); no cleanup job, no FK.
- **Any scheduler, repository, notification-service, or alarm-screen change** —
  the reuse of `setDismissedUntil` + `snoozedUntil` is deliberately the entire
  surface.
