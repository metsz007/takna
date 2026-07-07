import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/core/widget/next_reminder_snapshot.dart';

/// Minimal Reminder builder (mirrors home_widget_test's helper).
Reminder _r({
  required String id,
  String title = 't',
  String? rrule,
  required DateTime start,
  DateTime? snoozedUntil,
  bool enabled = true,
}) =>
    Reminder(
      id: id,
      title: title,
      notes: null,
      startDateTime: start,
      timeZone: 'UTC',
      isTemplate: false,
      rruleString: rrule,
      offsetMinutes: 0,
      snoozeMinutes: 10,
      nagMinutes: 0,
      isEnabled: enabled,
      isAlarm: true,
      snoozedUntil: snoozedUntil,
      soundKey: null,
      createdAt: start,
      updatedAt: start,
    );

void main() {
  // Anchor on a fixed midday so "today" math and h:mm formatting are stable.
  final now = DateTime(2026, 7, 7, 12, 0);

  test('lists today\'s enabled occurrences, earliest first', () {
    final one = now.add(const Duration(hours: 1)); // 1 PM
    final three = now.add(const Duration(hours: 3)); // 3 PM
    final five = now.add(const Duration(hours: 5)); // 5 PM
    final snap = todayListSnapshot([
      _r(id: 'c', title: 'Five', start: five),
      _r(id: 'a', title: 'One', start: one),
      _r(id: 'b', title: 'Three', start: three),
    ], now);

    expect(snap.rows.map((r) => r.title).toList(), ['One', 'Three', 'Five']);
    expect(snap.rows[0].time, DateFormat('h:mm a').format(one));
    expect(snap.rows[1].time, DateFormat('h:mm a').format(three));
    expect(snap.rows[2].time, DateFormat('h:mm a').format(five));
    expect(snap.more, 0);
  });

  test('excludes disabled, past, and not-today', () {
    final snap = todayListSnapshot([
      _r(
          id: 'disabled',
          title: 'Disabled',
          start: now.add(const Duration(hours: 1)),
          enabled: false),
      _r(id: 'past', title: 'Past', start: now.subtract(const Duration(hours: 1))),
      _r(id: 'tomorrow', title: 'Tomorrow', start: now.add(const Duration(days: 1))),
      _r(id: 'real', title: 'Real', start: now.add(const Duration(hours: 2))),
    ], now);

    expect(snap.rows.map((r) => r.title).toList(), ['Real']);
    expect(snap.more, 0);
  });

  test('snooze appears at its snooze time today', () {
    final snoozeAt = now.add(const Duration(hours: 2)); // 2 PM
    final snap = todayListSnapshot([
      _r(
          id: 'snoozed',
          title: 'Snoozed',
          start: now.subtract(const Duration(hours: 1)),
          snoozedUntil: snoozeAt),
    ], now);

    expect(snap.rows.length, 1);
    expect(snap.rows[0].title, 'Snoozed');
    expect(snap.rows[0].time, DateFormat('h:mm a').format(snoozeAt));
  });

  test('caps at max with a "+N more" count', () {
    final reminders = [
      for (var i = 1; i <= 6; i++)
        _r(id: '$i', title: 'R$i', start: now.add(Duration(minutes: i * 30))),
    ];
    final snap = todayListSnapshot(reminders, now, max: 4);

    expect(snap.rows.length, 4);
    expect(snap.more, 2);
    // Earliest 4 kept.
    expect(snap.rows.map((r) => r.title).toList(), ['R1', 'R2', 'R3', 'R4']);
  });

  test('empty day → no rows', () {
    expect(todayListSnapshot([], now).rows, isEmpty);
    expect(todayListSnapshot([], now).more, 0);

    final allDisabled = todayListSnapshot([
      _r(id: 'a', start: now.add(const Duration(hours: 1)), enabled: false),
      _r(id: 'b', start: now.add(const Duration(hours: 2)), enabled: false),
    ], now);
    expect(allDisabled.rows, isEmpty);
    expect(allDisabled.more, 0);

    final tomorrowOnly = todayListSnapshot(
        [_r(id: 't', start: now.add(const Duration(days: 1)))], now);
    expect(tomorrowOnly.rows, isEmpty);
    expect(tomorrowOnly.more, 0);
  });
}
