---
status: in-progress
verified-by:
  - test/today_list_widget_test.dart
---

# Plan 37 — Today-list home-screen widget (static rows, no scroll)

**Outcome:** A second Android home-screen widget shows **today's** upcoming
enabled reminders as a short list (title + time per row, earliest first),
tapping it opens the app. It sits alongside the existing single-next-reminder
widget from plan 10 (unchanged) — a user picks whichever they want when placing
a widget. Its rows are pushed by the same `pushNextReminder` call at the tail of
`reconcile()` that already feeds the plan-10 widget, so the list is a disposable
display cache rebuilt from `startDateTime` + RRULE every time DB state changes,
on the identical refresh triggers — never a second source of truth.

**The scroll question, answered up front:** an Android RemoteViews *scrollable*
list needs a `RemoteViewsService` + `RemoteViewsFactory` in Kotlin, a
`setRemoteAdapter` wiring, a collection-item `PendingIntent` template, and the
data marshalled across the app↔widget process boundary — a large amount of
native code for a home widget that realistically shows a handful of same-day
reminders. This plan does **not** build that. It paints **up to 4 fixed rows**
(hide the empties) plus a "+N more" footer when the day is busier than 4, and
lets the tap open the app for the full list. // ponytail: static N-row layout,
no ListView / RemoteViewsService / RemoteViewsFactory — scrolling 4 items on a
home widget is not worth a service + factory + cross-process adapter. Ceiling:
if users routinely pack >4 same-day reminders and the "+N more" footer isn't
enough, the upgrade path is a `RemoteViewsService`-backed collection; until then
it stays YAGNI.

## Prereq

Plan 10 (`status: done`) — this reuses its entire spine: the `home_widget`
dependency, `next_reminder_snapshot.dart`, the push at the reconcile tail
(`scheduler.dart:150`), and the `HomeWidgetProvider` Kotlin base class. No new
dependency, no DB/schema change, no scheduler-logic change (the new push rides
inside the existing `pushNextReminder`, so `scheduler.dart` is not edited at
all). Android-only, offline — same guards as plan 10.

## What already exists (traced)

- **The one push choke point — reuse it, add no second call site.**
  `scheduler.dart:150` ends `_reconcile()` with:
  ```dart
  await pushNextReminder(reminders, floor);
  ```
  `reminders` is the post-disable **enabled** list; `floor` is `now` (or the
  vacation-pause resume instant). Every state change already funnels through
  here in both the foreground and the dead-app background isolate (plan 10's
  data-flow section, lines 62-83). Folding the today-list save into
  `pushNextReminder` means the new widget refreshes on **exactly** the plan-10
  triggers with **zero** scheduler diff — "keep the same refresh triggers"
  satisfied by construction.
- **The push helper to extend.** `next_reminder_snapshot.dart:45-62`
  `pushNextReminder(reminders, now)` — already `Platform.isAndroid`-guarded
  (`:46`), already wrapped in a `try/catch` that no-ops when the channel is
  absent (unit tests) or no widget is placed (`:59-61`), already does
  `HomeWidget.saveWidgetData(...)` + `HomeWidget.updateWidget(androidName: ...)`.
  The today-list keys save into this same body under the same guard/try, then a
  second `updateWidget(androidName: 'TodayListWidgetProvider')`.
- **The pure selection seam to mirror.** `next_reminder_snapshot.dart:15-31`
  `nextReminderSnapshot` iterates enabled reminders and picks the earliest via
  `effectiveNextFire`. The today-list snapshot is the same shape but keeps
  *every* occurrence that lands **today**, not just the single earliest.
  `_dayLabel` (`:35-39`) is not needed by the list (all rows are today) — reused
  only implicitly.
- **The occurrence expansion to call.** `recurrence.dart:35` `nextOccurrences(r,
  after, count)` yields skip-filtered wall-time occurrences strictly after
  `after`; `recurrence.dart:142` `effectiveNextFire` shows the snooze branch
  (`snoozedUntil` after `now`) the today-list must also honour so a snoozed
  reminder appears at its snooze time. No new recurrence code — just call
  `nextOccurrences` and take the same-day ones, plus a snooze-if-today check.
- **The Kotlin provider pattern to copy.** `ReminderWidgetProvider.kt:13-40`
  extends `es.antonborri.home_widget.HomeWidgetProvider`; `onUpdate` is handed
  the saved `SharedPreferences`, loops `appWidgetIds`, builds a `RemoteViews`,
  `setTextViewText` per field, `setOnClickPendingIntent(root, HomeWidgetLaunch‐
  Intent.getActivity(context, MainActivity::class.java))`. The today-list
  provider is the same class shape, painting N rows and `View.GONE`-ing empties.
- **The layout + drawable to reuse.** `res/layout/reminder_widget.xml` (gold
  eyebrow + title + big time on `@drawable/reminder_widget_bg`) and
  `res/drawable/reminder_widget_bg.xml` (teal gradient, 22dp corners, matching
  the app hero). The new layout reuses `reminder_widget_bg` verbatim; only the
  row structure differs.
- **The provider-metadata + manifest pattern.** `res/xml/reminder_widget_info.xml`
  (`updatePeriodMillis="0"`, `initialLayout`, `resizeMode`) and the
  `<receiver>` block at `AndroidManifest.xml:36-42`. The new widget is a second
  copy of each.
- **The test template.** `test/home_widget_test.dart` — pure, no platform
  channel, a minimal `_r(...)` `Reminder` builder anchored on a fixed midday
  (`DateTime(2026, 7, 7, 12, 0)`). The new test copies this harness.

## Context (files this touches)

- `lib/core/widget/next_reminder_snapshot.dart` — **edit**. Add a pure
  `todayListSnapshot(reminders, now, {int max = 4})` next to `nextReminderSnapshot`;
  extend `pushNextReminder` to also save the today-list keys and update the
  second provider.
- `android/app/src/main/res/layout/today_list_widget.xml` — **new** static
  layout: eyebrow + 4 fixed rows + a "+N more" footer.
- `android/app/src/main/res/xml/today_list_widget_info.xml` — **new** provider
  metadata (taller `minHeight`).
- `android/app/src/main/kotlin/com/metsz007/takna/TodayListWidgetProvider.kt` —
  **new** provider painting the rows.
- `android/app/src/main/AndroidManifest.xml` — **one** more `<receiver>`.
- `test/today_list_widget_test.dart` — **new**, pure.

No scheduler, repository, notification-service, DB, router, home-screen, or
`ReminderWidgetProvider` change. Plan 10's widget and its test are untouched.

## Steps

1. **Pure snapshot — `next_reminder_snapshot.dart`.** Add below
   `nextReminderSnapshot`:
   ```dart
   /// Today's upcoming *enabled* occurrences relative to [now] — title + time
   /// per row, earliest first, capped at [max] rows. `more` counts occurrences
   /// beyond the cap (rendered as a "+N more" footer). Pure — no platform
   /// channel. Same enabled/skip/snooze rules as the home list, so the widget
   /// never disagrees with the app.
   ({List<({String title, String time})> rows, int more}) todayListSnapshot(
       List<Reminder> reminders, DateTime now, {int max = 4}) {
     final endOfToday = DateTime(now.year, now.month, now.day + 1);
     final hits = <({String title, DateTime at})>[];
     for (final r in reminders) {
       if (!r.isEnabled) continue;
       for (final at in nextOccurrences(r, now, max)) {
         if (!at.isBefore(endOfToday)) break; // strictly-after now, ascending
         hits.add((title: r.title, at: at));
       }
       final s = r.snoozedUntil;
       if (s != null && s.isAfter(now) && s.isBefore(endOfToday)) {
         hits.add((title: r.title, at: s));
       }
     }
     hits.sort((a, b) => a.at.compareTo(b.at));
     final rows = [
       for (final h in hits.take(max))
         (title: h.title, time: DateFormat('h:mm a').format(h.at))
     ];
     return (rows: rows, more: hits.length - rows.length);
   }
   ```
   // ponytail: `nextOccurrences(r, now, max)` + a same-day `break` is the whole
   // "today" filter — no new recurrence helper. A sub-daily reminder can
   // legitimately contribute several rows; the per-reminder `max` bound keeps
   // one runaway hourly rule from swamping the list before the global cap.
   // ponytail: a snoozed reminder whose today occurrence also still lies ahead
   // could appear twice (rare — snooze normally follows a *fired* occurrence
   // whose next instance is tomorrow). Cosmetic; not worth a dedup pass. Add a
   // `(title, minute)` de-dupe only if it shows up in practice.

2. **Extend the push (same file, same function).** Inside `pushNextReminder`,
   after the existing `saveWidgetData`/`updateWidget` for the single-next widget
   (`:52-58`), still inside the `try`, add:
   ```dart
   final today = todayListSnapshot(reminders, now);
   await HomeWidget.saveWidgetData('today_count', today.rows.length);
   for (var i = 0; i < today.rows.length; i++) {
     await HomeWidget.saveWidgetData('today_title_$i', today.rows[i].title);
     await HomeWidget.saveWidgetData('today_time_$i', today.rows[i].time);
   }
   await HomeWidget.saveWidgetData(
       'today_more', today.more > 0 ? '+${today.more} more' : '');
   await HomeWidget.updateWidget(androidName: 'TodayListWidgetProvider');
   ```
   // ponytail: one function, one call site, zero scheduler change — the today
   // list rides the exact reconcile-tail push the plan-10 widget already uses,
   // so both widgets refresh on identical triggers. Reuses the existing
   // `Platform.isAndroid` guard (`:46`) and `try/catch` (`:59-61`): off Android
   // and in unit tests this whole block silently no-ops. `now` here is the
   // scheduler's `floor`, so a vacation pause lists the resume-day occurrences —
   // consistent with the single-next widget, which already uses `floor`.
   // ponytail: `today_count` tells the native side how many rows to show; there
   // is no upper-bound loop past `max` because `todayListSnapshot` already caps
   // at 4. A shrinking day (fewer reminders than last push) is handled native-
   // side by `View.GONE` on rows `>= today_count`, so stale keys never linger.

3. **Layout — `res/layout/today_list_widget.xml` (new).** Vertical
   `LinearLayout` root `@+id/widget_root` on `@drawable/reminder_widget_bg`
   (reuse it) with the same paddings as `reminder_widget.xml`. Contents:
   - A gold eyebrow `TextView` reading `TODAY` (copy the `#E0A43B` / 10sp / bold
     / `letterSpacing="0.14"` style from `reminder_widget.xml:15-24`).
   - **Four** row `LinearLayout`s `@+id/row_0` … `@+id/row_3`, each horizontal,
     `layout_marginTop="8dp"`, holding a title `TextView`
     `@+id/today_title_0` … `_3` (`layout_weight="1"`, `maxLines="1"`,
     `ellipsize="end"`, `#F4EDE1`, 15sp) and a time `TextView`
     `@+id/today_time_0` … `_3` (`wrap_content`, `#A7BEC2`, 14sp,
     `layout_marginLeft="8dp"`).
   - A footer `TextView` `@+id/today_more` (`#A7BEC2`, 12sp, `TAKNA`-muted),
     `layout_marginTop="6dp"`, default `visibility="gone"`.
   // ponytail: four hand-written rows, not a `<ListView>` — no service, no
   // adapter, no item template. The rows are declared once in XML; the provider
   // just fills or hides them.

4. **Provider metadata — `res/xml/today_list_widget_info.xml` (new).** Copy
   `reminder_widget_info.xml` and raise the height for four rows, e.g.
   `minWidth="180dp"`, `minHeight="180dp"`, `updatePeriodMillis="0"` (we push on
   reconcile — no OS polling, // ponytail same as plan 10),
   `initialLayout="@layout/today_list_widget"`,
   `resizeMode="horizontal|vertical"`, `widgetCategory="home_screen"`.

5. **Kotlin provider — `TodayListWidgetProvider.kt` (new)**, package
   `com.metsz007.takna`, extending `HomeWidgetProvider` exactly like
   `ReminderWidgetProvider`:
   ```kotlin
   package com.metsz007.takna

   import android.appwidget.AppWidgetManager
   import android.content.Context
   import android.content.SharedPreferences
   import android.view.View
   import android.widget.RemoteViews
   import es.antonborri.home_widget.HomeWidgetLaunchIntent
   import es.antonborri.home_widget.HomeWidgetProvider

   class TodayListWidgetProvider : HomeWidgetProvider() {
       // Fixed rows — no ListView. Parallel arrays keep onUpdate a flat loop.
       private val rowIds = intArrayOf(R.id.row_0, R.id.row_1, R.id.row_2, R.id.row_3)
       private val titleIds =
           intArrayOf(R.id.today_title_0, R.id.today_title_1, R.id.today_title_2, R.id.today_title_3)
       private val timeIds =
           intArrayOf(R.id.today_time_0, R.id.today_time_1, R.id.today_time_2, R.id.today_time_3)

       override fun onUpdate(
           context: Context,
           appWidgetManager: AppWidgetManager,
           appWidgetIds: IntArray,
           widgetData: SharedPreferences,
       ) {
           val count = widgetData.getInt("today_count", 0)
           for (id in appWidgetIds) {
               val views = RemoteViews(context.packageName, R.layout.today_list_widget).apply {
                   for (i in rowIds.indices) {
                       if (i < count) {
                           setViewVisibility(rowIds[i], View.VISIBLE)
                           setTextViewText(titleIds[i], widgetData.getString("today_title_$i", ""))
                           setTextViewText(timeIds[i], widgetData.getString("today_time_$i", ""))
                       } else {
                           setViewVisibility(rowIds[i], View.GONE)
                       }
                   }
                   val more = widgetData.getString("today_more", "") ?: ""
                   setTextViewText(R.id.today_more, more)
                   setViewVisibility(R.id.today_more, if (more.isEmpty()) View.GONE else View.VISIBLE)
                   setOnClickPendingIntent(
                       R.id.widget_root,
                       HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java),
                   )
               }
               appWidgetManager.updateAppWidget(id, views)
           }
       }
   }
   ```
   // ponytail: no empty-state string here — an empty day means `today_count == 0`,
   // every row GONE, leaving just the `TODAY` eyebrow. That reads fine ("nothing
   // left today") without a dedicated widget field. Add one only if the bare
   // eyebrow feels too terse on device. Tap opens the app plainly — no per-row
   // deep-link (same call as `ReminderWidgetProvider`, same ceiling as plan 10).
   Confirm `es.antonborri.home_widget` still matches the pinned `home_widget`
   version (unchanged from plan 10).

6. **Manifest — `AndroidManifest.xml`.** Add a second `<receiver>` beside the
   one at `:36-42`:
   ```xml
   <receiver android:name=".TodayListWidgetProvider" android:exported="true">
       <intent-filter>
           <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />
       </intent-filter>
       <meta-data android:name="android.appwidget.provider"
           android:resource="@xml/today_list_widget_info" />
   </receiver>
   ```

## Done when

- `test/today_list_widget_test.dart` (new) passes — pure, no platform channels,
  copying `home_widget_test.dart`'s `_r(...)` builder and the fixed
  `now = DateTime(2026, 7, 7, 12, 0)` anchor:
  - **Lists today's enabled occurrences, earliest first:** three enabled
    reminders at 1 PM, 3 PM, 5 PM today → `rows` has three entries in time
    order, each `.time` matching `DateFormat('h:mm a')`; `more == 0`.
  - **Excludes disabled, past, and not-today:** a disabled reminder, a
    past-today one, and one starting tomorrow are all absent.
  - **Snooze appears at its snooze time today:** a fired-and-snoozed reminder
    (`start` past, `snoozedUntil` = 2 PM today) shows a row at 2 PM.
  - **Caps at `max` with a "+N more" count:** six enabled reminders today with
    `max: 4` → `rows.length == 4` and `more == 2`.
  - **Empty day → no rows:** an empty list, an all-disabled list, and a list
    whose only reminder fires tomorrow each give `rows` empty and `more == 0`.
- `flutter analyze` clean; `test/home_widget_test.dart` and `scheduler_test.dart`
  still pass unchanged (the new push block sits inside the same
  `Platform.isAndroid` + `try/catch` that no-ops under `flutter test`, and
  `nextReminderSnapshot` / `pushNextReminder`'s existing keys are untouched).
- [ ] Manual (device/emulator): create three reminders due later **today** →
  long-press home → **Widgets** → Takna → place the **today-list** widget → it
  shows all three, earliest first, title + time. The plan-10 single-next widget
  is still separately placeable and unchanged.
- [ ] Manual: add a fourth reminder sooner than the others → list re-sorts with
  it on top within a moment (reconcile-on-write). Add enough to exceed 4 →
  "+N more" footer appears; the visible rows are the earliest 4.
- [ ] Manual: complete/dismiss the earliest one (let an alarm-style one ring and
  tap Dismiss) → it drops off and the list advances (background-isolate reconcile
  pushes both widgets).
- [ ] Manual: a day with nothing left → widget shows just the `TODAY` eyebrow,
  no rows, no crash. Tap the widget → the app opens.
- [ ] Manual: reboot with the widget placed → it re-renders its last pushed rows
  (native `onUpdate` reads persisted `SharedPreferences`); opening the app
  re-pushes fresh.

## Out of scope

- **A true scrollable `RemoteViews` list** (`RemoteViewsService` +
  `RemoteViewsFactory` + `setRemoteAdapter`) — deliberately replaced by 4 static
  rows + a "+N more" footer; that's the whole point of this plan. Add only if
  the footer proves insufficient in practice.
- **Per-row tap → that reminder's detail** — tapping anywhere opens the app,
  same as plan 10. Collection-item click templates are part of the
  RemoteViewsService path we're skipping.
- **Tomorrow / multi-day / a mini agenda** — strictly today's remaining
  occurrences.
- **Quick actions from the widget** (snooze/dismiss/complete a row) — needs
  action `PendingIntent`s and a background handler; separate plan if wanted.
- **iOS / WidgetKit** — Android-only, per plan 10 and the Android-only project
  rule.
- **A WorkManager tick to refresh at the exact fire instant** for
  notification-style reminders the user never taps — same disposable-cache
  ceiling plan 10 documents; the widget can show a just-passed row until the next
  reconcile. Add only if it bites.
- **Storing anything derived in the DB** — the rows live only in `home_widget`'s
  store, rebuilt by reconcile (same allowance plan 10 established).
- **Touching the plan-10 widget** (`ReminderWidgetProvider`, `reminder_widget*`)
  — left exactly as is.
