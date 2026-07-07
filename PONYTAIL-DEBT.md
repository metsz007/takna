# Ponytail debt ledger

Deliberate shortcuts marked with `ponytail:` comments, each naming its ceiling
and upgrade trigger. Regenerate with `/ponytail-debt`. Last scan: 2026-07-08.

## lib/core/scheduler/scheduler.dart
- `:36`, reconcile serialization is per-isolate only. ceiling: a background-isolate reconcile can race an in-app one on the OS queue (rare: action tap vs in-app mutation). upgrade: shared OS-level lock / single reconcile entry point, if it ever bites.
- `:109`, heads-up fire consumes one of the reminder's 10 window slots. ceiling: daily+heads-up queues ~5 days out instead of 10 (self-healing via re-arm). upgrade: revisit only for a deep pre-queued horizon.

## lib/core/database/database.dart
- `:77`, single-row one-column `AppState` table, not a KV store. ceiling: exactly one cross-isolate setting. upgrade: widen to KV when a second one appears.
- `:160`, fired-events prune-on-insert with 90-day cap, no background job. ceiling: hundreds of fires/day. upgrade: switch to keep-last-N.

## lib/core/notifications/notification_service.dart
- `:58`, offset-scan timezone fallback kept behind the plugin lookup. ceiling: DST ambiguity, but only on the rare fallback path. upgrade: none named — `no-trigger`.

## lib/core/widget/next_reminder_snapshot.dart
- `:46`, widget is Android-only. ceiling: no iOS widget. upgrade: "separate plan" (parked by the Android-only directive, 2026-07-08).

## lib/features/reminders/presentation/screens/home_screen.dart
- `:238`, tag chips styled inline, no shared `TkChip`. upgrade: when more callers earn the abstraction.
- `:278`, quick-timer chips copy the same look. upgrade: same as above.

## lib/features/reminders/presentation/screens/alarm_screen.dart
- `:70`, notes read folded into the existing `getById`. rationale, no ceiling — `no-trigger`.
- `:92`, presets loaded in a separate prefs call. rationale (cached instance, free) — `no-trigger`.
- `:190`, notes shown label-less, clamped to 4 display lines. upgrade: none named — `no-trigger`.

## lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart
- `:16`, imports `distinctTags` from home_screen instead of a util file. upgrade: hoist at the third caller.
- `:206`, tag is free text, no length cap/normalization. upgrade: none named — `no-trigger`.
- `:257`, suggestion chips uncapped (Wrap just flows). upgrade: cap if someone has 30+ tags.
- `:327`, recurrence end date kept when switching DAILY→WEEKLY. judgment call ("probably intended") — `no-trigger`.
- `:552`, nag count options 2/4/8 only. ceiling: 8, verified by plan 25's window math. upgrade: raise `_perReminder` (explicitly out of scope there).
- `:694`, tag-suggestion pill is the third inline chip copy. explicitly declines the abstraction — `no-trigger` (deliberate).

## lib/features/reminders/domain/
- `challenge.dart:21`, one fixed math difficulty band. upgrade: new branch keyed off the `challenge` string if users ask.
- `alarm_report.dart:84`, streak counts clean days, capped at the 7-day window. upgrade: none named — `no-trigger`.

## lib/features/settings/presentation/settings_screen.dart
- `:120`, snooze preset options one curated list (5–60 min), duplicates allowed. upgrade: none named — `no-trigger` (the numeric-field trigger lives in plan 22; killed by challenge 2026-07-08).

## android/app/src/main/kotlin/com/metsz007/takna/MainActivity.kt
- `:15`, volume-ramp constants marked as THE calibration knob. ceiling: OEM volume curves vary. upgrade: tune the three constants per device; guardrails (audible start, full ramp) must hold.

---

**21 markers, 9 with no trigger.** About half the no-trigger rows are rationale
notes (documenting why the simple thing is right), not rotting debt — the
watch-worthy ones are the timezone fallback (`notification_service.dart:58`)
and the tag length cap (`add_edit_reminder_screen.dart:206`).
