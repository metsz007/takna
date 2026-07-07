---
status: in-progress
verified-by:
  - test/missed_banner_test.dart
---

# Plan 31 — Missed-alarm banner on home

**Outcome:** When Takna has recorded alarm occurrences that fired-time passed
without any ring/snooze/dismiss event, the home screen shows one compact,
tappable banner — "N alarms had no ring recorded" — that pushes to the existing
`/history` screen. Misses stop being buried behind Settings → Alarm history and
become a glanceable nudge. The banner is **entirely a read-time surface over
the report that already exists** (`alarmReportProvider` → `buildAlarmReport`,
`providers.dart:38-43`); it derives nothing new, stores nothing, and inherits
the honest semantics that report already encodes. It renders nothing when there
are no misses (the common case), so a healthy user's home looks exactly as
today.

## Prereq

None. Everything the banner needs is already shipped and tested:

- **The miss derivation** — `buildAlarmReport(reminders, events, now)` and
  `missedOccurrences(...)` in
  `lib/features/reminders/domain/alarm_report.dart` (plan 12), verified by
  `test/alarm_report_test.dart`.
- **The provider** — `alarmReportProvider` (`providers.dart:38-43`), an
  `autoDispose FutureProvider<AlarmReport>` that watches `remindersStreamProvider`
  and re-reads `db.allEvents()` on every rebuild.
- **The destination** — the `/history` route (`router.dart:109`) →
  `HistoryScreen`, which already lists these same misses under a "No ring
  recorded" section (`history_screen.dart:75-93`).

No schema change, no `build_runner` regen, no new dependency, no scheduler /
notification / `reconcile()` change. Read-only over existing data.

## What "missed" honestly means (traced — do not widen it)

CLAUDE.md: the UI must never claim reliability it hasn't verified. The banner
must claim exactly what `buildAlarmReport` can prove and no more. Traced from
the code the banner reads:

- **The only recorded facts are `fired_events` rows** — `(reminderId, title,
  kind, firedAt)`, `kind ∈ {fired, dismissed, snoozed}`
  (`database.dart` `FiredEvents`, plan 04). A `'fired'` row is written when the
  full-screen ring UI opens (`alarm_screen.dart` initState); `'dismissed'` /
  `'snoozed'` when a shade action is handled
  (`notification_service.dart` `handleNotificationAction`, plan 04). There is
  **no OS delivery callback** — a notification posted while the app is dead and
  swiped away logs nothing (plan 04 "Out of scope").
- **So "missed" = a past occurrence's fire instant with no event of any kind
  near it.** `missedOccurrences` (`alarm_report.dart:24-38`) re-expands
  `pastOccurrences` over the 7-day window, subtracts `offsetMinutes` to get the
  fire instant, and flags it only if **no** `fired_events` row for that reminder
  falls in `[fireInstant - 2min, nextFireInstant)`. A **snoozed** or
  **dismissed** occurrence is therefore *covered*, not missed.
- **Scope is already narrowed to what can be honest**
  (`buildAlarmReport`, `alarm_report.dart:58`):
  `r.isAlarm && r.isEnabled && !r.isTemplate`. Notification-mode reminders log
  nothing on delivery, so a gap there is meaningless and they are excluded.
  Disabled reminders have occurrences we never scheduled — excluded. Templates
  never fire — excluded. **Skipped** occurrences are dropped inside
  `pastOccurrences` (reuses `decodeSkips`).
- **The wording is already soft on the sibling surface** — `HistoryScreen`
  labels this section `'No ring recorded'` and says "Some alarms had no ring
  recorded" (`history_screen.dart:70,75`), never "you missed this." The banner
  reuses that exact phrasing so the two surfaces agree.

**Two false-positive edges the banner must not scream past** (honest-UI):

1. **A just-passed occurrence** (fire instant a minute ago) is flagged before
   the ring UI has had a chance to log `'fired'`. In practice home is not
   visible while an alarm rings full-screen, so by the time the user is back on
   home the `'fired'` row exists — the window is seconds and not user-facing.
   Not worth machinery; noted, not guarded.
2. **A vacation pause** (plan 15) suppresses scheduling, so an enabled
   recurring alarm's occurrences *during* a pause window have no events and are
   flagged missed. Past pause windows are **not retained** (only a single
   `getPausedUntil` resume timestamp), so they can't be honestly reconstructed —
   `buildAlarmReport` already can't account for them, and `HistoryScreen` already
   inherits this. The banner does **one** cheap thing the history screen
   doesn't: while a pause is *currently active* it renders nothing, so the loud
   `_PauseBanner` and a "you missed alarms" banner never contradict each other
   on the same screen. Historical pause windows remain out of scope (below).

## Context (files this touches)

- `lib/features/reminders/presentation/widgets/missed_alarm_banner.dart` —
  **new**. A public `MissedAlarmBanner` `ConsumerWidget`, sibling of
  `widgets/reliability_banner.dart`. Follows `_PauseBanner`'s self-contained
  pattern (`home_screen.dart:332-372`): owns its outer `Padding`, returns
  `const SizedBox.shrink()` when there is nothing to show, so no empty gap.
- `lib/features/reminders/presentation/screens/home_screen.dart` — add one
  `const MissedAlarmBanner()` line to the `_HomeList` `ListView` (near the
  existing reliability-banner block, ~219-224) and its import.
- `test/missed_banner_test.dart` — **new**; mirrors the `hero_copy_test.dart`
  harness (pump `HomeScreen` in a plain `MaterialApp` with `ProviderScope`
  overrides), swapping the overridden provider for `alarmReportProvider`.

Not touched: `alarm_report.dart`, `providers.dart`, `database.dart`,
`history_screen.dart`, `router.dart`, the scheduler, the notification service.
The derivation and the destination already exist — this plan only adds the
banner between them.

## Steps

1. **New banner — `widgets/missed_alarm_banner.dart`.** Public `ConsumerWidget`
   modelled on `_PauseBanner` (self-contained: own padding, own shrink) and on
   `ReliabilityBanner`'s soft-attention look (`t.accentSoft` fill / `t.accentInk`
   text — the same "your alarms need attention" family). Reads the two providers
   already used elsewhere on home; adds no fetch of its own.
   ```dart
   import 'package:flutter/material.dart';
   import 'package:flutter_riverpod/flutter_riverpod.dart';
   import 'package:go_router/go_router.dart';

   import '../../../../core/theme/theme.dart';
   import '../providers.dart';

   /// Compact home nudge: enabled alarm-mode occurrences whose fire time passed
   /// with no ring/snooze/dismiss recorded. Reuses alarmReportProvider wholesale
   /// — derives and stores nothing. Soft "no ring recorded" wording matches the
   /// HistoryScreen section it links to. Renders nothing when there are no
   /// misses (the common case) or while a vacation pause is currently active.
   class MissedAlarmBanner extends ConsumerWidget {
     const MissedAlarmBanner({super.key});

     @override
     Widget build(BuildContext context, WidgetRef ref) {
       final t = context.tk;
       // Currently paused → the loud _PauseBanner already owns the screen; a
       // "you missed alarms" line beside it would contradict a deliberate pause.
       final paused = ref.watch(pausedUntilProvider).value;
       if (paused != null && paused.isAfter(DateTime.now())) {
         return const SizedBox.shrink();
       }
       // null while the report resolves → show nothing (no flash before we know).
       final n = ref.watch(alarmReportProvider).value?.missed.length ?? 0;
       if (n == 0) return const SizedBox.shrink();

       final label = n == 1
           ? '1 alarm had no ring recorded'
           : '$n alarms had no ring recorded';
       return Padding(
         padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
         child: GestureDetector(
           behavior: HitTestBehavior.opaque,
           onTap: () => context.push('/history'),
           child: Container(
             padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
             decoration: BoxDecoration(
                 color: t.accentSoft, borderRadius: BorderRadius.circular(14)),
             child: Row(children: [
               Icon(Icons.notifications_off_outlined, size: 18, color: t.accentInk),
               const SizedBox(width: 10),
               Expanded(
                 child: Text('$label · tap to review',
                     style: body(12, FontWeight.w600, t.accentInk, height: 1.4)),
               ),
               Icon(Icons.chevron_right, size: 18, color: t.accentInk),
             ]),
           ),
         ),
       );
     }
   }
   ```
   // ponytail: count-only, no per-miss list on the banner — the /history screen
   // it links to already itemizes them (history_screen.dart:82-91). One tap to
   // the full detail beats duplicating rows + a third copy of `_dayLabel` here.
   // ponytail: reuses `alarmReportProvider` untouched — the honest scoping
   // (isAlarm/isEnabled/!isTemplate, snooze/dismiss = covered, skips excluded)
   // lives in buildAlarmReport and is already tested; do NOT re-derive here.

2. **Mount it — `home_screen.dart`.** Import the new widget beside the
   reliability import (line 15):
   ```dart
   import '../widgets/missed_alarm_banner.dart';
   ```
   In `_HomeList`'s `ListView` children, add `const MissedAlarmBanner()` right
   after the reliability-banner block (after line 224, before the `hero` block).
   It is self-shrinking like `_PauseBanner`, so no `if (...)` wrapper and no
   empty padding when there are no misses:
   ```dart
   if (!reliable)
     const Padding(
       padding: EdgeInsets.fromLTRB(20, 16, 20, 0),
       child: ReliabilityBanner(),
     ),
   const MissedAlarmBanner(), // self-shrinks when no misses / while paused
   if (hero != null)
     ...
   ```
   // ponytail: placed with the other attention banners above the hero. It's
   // global like reliability/pause — it ignores the tag filter (a miss on a
   // filtered-out tag is still a miss worth surfacing).

3. **No change to the report cost model — just note it.** `alarmReportProvider`
   is now watched from the always-mounted home screen, so the 7-day RRULE
   re-expansion + one `allEvents()` read runs on every reminder change even for
   users who never open history. It's small (enabled alarm reminders only, 7-day
   window, prune-capped events table) and already runs on each history open.
   // ponytail: no memoization/throttle — measure before optimizing. Ceiling: if
   // a huge reminder set makes home janky, cache the report or shrink
   // `_reportWindow`; both live in the domain layer, untouched by this plan.

## Done when

- `test/missed_banner_test.dart` (new) passes — mirrors `hero_copy_test.dart`:
  pump the real `HomeScreen` in a plain `MaterialApp(home: HomeScreen())` inside
  a `ProviderScope`, overriding `remindersStreamProvider` (one enabled reminder
  so `_HomeList`, not `_EmptyState`, renders), `reliabilityProvider`
  (`ReliabilityStatus(true, true)` so no reliability banner competes),
  `pausedUntilProvider` (`async => null`), and `alarmReportProvider` with a
  fabricated `AlarmReport`. Build `AlarmReport(const [], const {}, missedList,
  0)` directly with a list of `MissedAlarm('rid', 'Take pills', <DateTime>)` —
  no DB needed. `pumpAndSettle`, then assert on rendered copy (navigation needs
  a router, which this harness omits — assert text/absence only, like
  `hero_copy_test`):
  - **Misses → banner with count:** `missed` of length 2 →
    `find.textContaining('2 alarms had no ring recorded')` is `findsOneWidget`.
  - **Singular wording:** `missed` of length 1 →
    `find.textContaining('1 alarm had no ring recorded')` (`findsOneWidget`) and
    `find.textContaining('alarms')` (`findsNothing`).
  - **No misses → nothing:** `missed` empty → `find.textContaining('no ring
    recorded')` is `findsNothing`; the rest of home (the hero title "Take pills")
    still renders (banner is additive, self-shrinking).
  - **Paused → suppressed:** override `pausedUntilProvider` to
    `async => DateTime.now().add(const Duration(days: 2))` with a non-empty
    `missed` → `find.textContaining('no ring recorded')` is `findsNothing` (the
    active pause hides it).
- `flutter analyze` clean.
- Existing suites still green — especially `test/hero_copy_test.dart`,
  `test/quick_timer_test.dart`, `test/error_state_test.dart`,
  `test/alarm_report_test.dart` (the report is unchanged; the banner is purely
  additive and self-shrinks to nothing when `missed` is empty).
- [ ] Manual (device/emulator): create an enabled daily alarm-mode reminder with
  a start time earlier today, disable then re-enable it so a past occurrence
  exists with no `fired_events` row → return to home → the amber
  "1 alarm had no ring recorded · tap to review" banner shows above the hero.
- [ ] Manual: tap the banner → lands on the Alarm history screen, and the same
  reminder is listed under "No ring recorded" (counts match).
- [ ] Manual: let a real alarm ring and open full-screen (logs `'fired'`) → back
  on home the banner does not count that occurrence.
- [ ] Manual: start a vacation pause → the missed banner disappears while the
  `_PauseBanner` is shown (no contradictory pair); it may reappear after the
  pause ends for occurrences during the pause (known limitation, below).
- [ ] Manual: a notification-style (non-alarm) reminder with the same gap does
  **not** produce a banner.

## Out of scope

- **Any new "missed" derivation, column, or window.** The banner reuses
  `alarmReportProvider` / `buildAlarmReport` exactly as-is — miss detection stays
  computed at read time (CLAUDE.md). Widening the 7-day `_reportWindow` or
  changing miss semantics is a change to `alarm_report.dart`, not this plan.
- **A per-miss list, dismiss/acknowledge action, or "mark as seen" state on the
  banner.** Count + one tap to `/history`, which already itemizes them. A
  genuine past miss stays counted until it ages out of the 7-day window; no
  dismiss affordance (add only if the stickiness annoys someone — YAGNI).
- **Excluding occurrences that fell within a *past* vacation-pause window.** Past
  pause windows aren't retained (only the current resume timestamp), so they
  can't be honestly reconstructed; the banner inherits `HistoryScreen`'s existing
  behavior and only suppresses itself while a pause is *currently* active.
- **Missed detection for notification-mode reminders or one-time alarms** —
  impossible/ambiguous with the recorded data; already excluded by
  `buildAlarmReport` (plan 12 "Out of scope"), and this surface does not widen it.
- **Home-widget or notification surfacing of misses** — the in-app home banner
  is the ask; a launcher-widget or push nudge is a separate plan if wanted.
- **Any change to `reconcile()`, the scheduler window, the notification queue,
  the `fired_events` schema, or the history screen itself.**
