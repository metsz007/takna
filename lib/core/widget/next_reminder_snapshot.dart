import 'dart:io';

import 'package:flutter/material.dart' show DateUtils;
import 'package:home_widget/home_widget.dart';
import 'package:intl/intl.dart';

import '../../features/reminders/domain/recurrence.dart';
import '../database/database.dart';

/// Title + day/time labels for the earliest upcoming *enabled* reminder
/// relative to [now], or null when nothing is upcoming. Pure — no platform
/// channel. Selection matches the home hero (effectiveNextFire, earliest wins)
/// so the app and the widget never disagree. Day and time stay separate so the
/// widget can typeset them like the hero card (small day, big time).
({String title, String day, String time})? nextReminderSnapshot(
    List<Reminder> reminders, DateTime now) {
  ({Reminder r, DateTime at})? best;
  for (final r in reminders) {
    if (!r.isEnabled) continue;
    final next = effectiveNextFire(r, now);
    if (next != null && (best == null || next.at.isBefore(best.at))) {
      best = (r: r, at: next.at);
    }
  }
  if (best == null) return null;
  return (
    title: best.r.title,
    day: _dayLabel(best.at, now),
    time: DateFormat('h:mm a').format(best.at),
  );
}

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
// ponytail: `nextOccurrences(r, now, max)` + a same-day `break` is the whole
// "today" filter — no new recurrence helper. A sub-daily reminder can
// legitimately contribute several rows; the per-reminder `max` bound keeps
// one runaway hourly rule from swamping the list before the global cap.
// ponytail: a snoozed reminder whose today occurrence also still lies ahead
// could appear twice (rare — snooze normally follows a *fired* occurrence
// whose next instance is tomorrow). Cosmetic; not worth a dedup pass. Add a
// `(title, minute)` de-dupe only if it shows up in practice.

/// Today / Tomorrow / date — pure twin of home_screen's `_dayLabel` (takes an
/// explicit [now] so it stays testable off a real clock).
String _dayLabel(DateTime d, DateTime now) {
  if (DateUtils.isSameDay(d, now)) return 'Today';
  if (DateUtils.isSameDay(d, now.add(const Duration(days: 1)))) return 'Tomorrow';
  return DateFormat(d.year == now.year ? 'EEE, MMM d' : 'EEE, MMM d, y').format(d);
}

/// Pushes the current snapshot to the Android home-screen widget. No-op off
/// Android (iOS widget is a separate plan) and never throws into the caller —
/// the widget is a disposable display cache, so a missing channel (unit tests)
/// or an unplaced widget must not break reconcile.
Future<void> pushNextReminder(List<Reminder> reminders, DateTime now) async {
  if (!Platform.isAndroid) return; // ponytail: iOS widget = separate plan
  final snap = nextReminderSnapshot(reminders, now);
  try {
    // Empty state is styled on the native side; the eyebrow label flips from
    // NEXT REMINDER (home hero's wording) to the app name so a blank widget
    // still reads as Takna.
    await HomeWidget.saveWidgetData(
        'label', snap == null ? 'TAKNA' : 'NEXT REMINDER');
    await HomeWidget.saveWidgetData('title', snap?.title ?? 'Nothing scheduled');
    await HomeWidget.saveWidgetData(
        'day', snap?.day ?? 'Tap to add a reminder');
    await HomeWidget.saveWidgetData('time', snap?.time ?? '');
    await HomeWidget.updateWidget(androidName: 'ReminderWidgetProvider');

    final today = todayListSnapshot(reminders, now);
    await HomeWidget.saveWidgetData('today_count', today.rows.length);
    for (var i = 0; i < today.rows.length; i++) {
      await HomeWidget.saveWidgetData('today_title_$i', today.rows[i].title);
      await HomeWidget.saveWidgetData('today_time_$i', today.rows[i].time);
    }
    await HomeWidget.saveWidgetData(
        'today_more', today.more > 0 ? '+${today.more} more' : '');
    await HomeWidget.updateWidget(androidName: 'TodayListWidgetProvider');
    // ponytail: one function, one call site, zero scheduler change — the today
    // list rides the exact reconcile-tail push the plan-10 widget already uses,
    // so both widgets refresh on identical triggers. Reuses the existing
    // `Platform.isAndroid` guard and `try/catch`: off Android and in unit tests
    // this whole block silently no-ops. `now` here is the scheduler's `floor`,
    // so a vacation pause lists the resume-day occurrences — consistent with
    // the single-next widget, which already uses `floor`.
    // ponytail: `today_count` tells the native side how many rows to show;
    // there is no loop past `max` because `todayListSnapshot` caps at 4. A
    // shrinking day is handled native-side by `View.GONE` on rows
    // `>= today_count`, so stale keys never linger.
  } catch (_) {
    // No channel / no widget placed → never break reconcile.
  }
}
