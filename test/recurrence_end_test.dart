import 'package:flutter_test/flutter_test.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/features/reminders/domain/recurrence.dart';

Reminder _r({String? rrule, required DateTime start}) => Reminder(
      id: 'x',
      title: 't',
      notes: null,
      startDateTime: start,
      timeZone: 'UTC',
      isTemplate: false,
      rruleString: rrule,
      offsetMinutes: 0,
      snoozeMinutes: 10,
      nagMinutes: 0,
      isEnabled: true,
      isAlarm: true,
      createdAt: start,
      updatedAt: start,
    );

void main() {
  final start = DateTime(2026, 7, 1, 9, 0);

  test('UNTIL bounds the series to the chosen day, inclusive', () {
    final rrule = withEndCondition('FREQ=DAILY', until: DateTime(2026, 7, 6));
    final r = _r(rrule: rrule, start: start);
    // Expanded from before the anchor: whole days Jul 1..6 at 09:00, none after.
    final occ = nextOccurrences(r, DateTime(2026, 6, 30), 50);
    expect(occ, [
      for (var d = 1; d <= 6; d++) DateTime(2026, 7, d, 9),
    ]);
  });

  test('COUNT caps from the true series start', () {
    final r = _r(rrule: 'FREQ=DAILY;COUNT=3', start: start);
    // From before the anchor: exactly 3 occurrences (Jul 1, 2, 3).
    expect(nextOccurrences(r, DateTime(2026, 6, 30), 5), [
      DateTime(2026, 7, 1, 9),
      DateTime(2026, 7, 2, 9),
      DateTime(2026, 7, 3, 9),
    ]);
    // Past the last one: series exhausted.
    expect(nextOccurrences(r, start.add(const Duration(days: 3)), 5), isEmpty);
  });

  test('COUNT anchors at startDateTime, not at the query point', () {
    final r = _r(rrule: 'FREQ=DAILY;COUNT=5', start: start);
    // after = Jul 3 09:00 (exclusive), mid-series → only Jul 4 and Jul 5 remain,
    // proving the 5-count is measured from the start, not from `after`.
    final occ = nextOccurrences(r, start.add(const Duration(days: 2)), 10);
    expect(occ, [DateTime(2026, 7, 4, 9), DateTime(2026, 7, 5, 9)]);
  });

  test('elapsed series → effectiveNextFire null', () {
    final r = _r(rrule: 'FREQ=DAILY;COUNT=3', start: start);
    expect(effectiveNextFire(r, start.add(const Duration(days: 3))), isNull);
  });

  group('splitRrule / withEndCondition round-trip', () {
    test('until round-trips to base + y/m/d', () {
      final until = DateTime(2026, 8, 15);
      final merged = withEndCondition('FREQ=DAILY', until: until);
      final parts = splitRrule(merged);
      expect(parts.base, 'FREQ=DAILY');
      expect(parts.count, isNull);
      expect(parts.until, DateTime(2026, 8, 15));
    });

    test('count round-trips to base + count', () {
      final merged = withEndCondition('FREQ=WEEKLY;BYDAY=MO', count: 12);
      final parts = splitRrule(merged);
      expect(parts.base, 'FREQ=WEEKLY;BYDAY=MO');
      expect(parts.until, isNull);
      expect(parts.count, 12);
    });

    test('a bare rule splits to itself with no end condition', () {
      final parts = splitRrule('FREQ=WEEKLY;BYDAY=MO');
      expect(parts.base, 'FREQ=WEEKLY;BYDAY=MO');
      expect(parts.until, isNull);
      expect(parts.count, isNull);
    });

    test('until wins when both are somehow passed', () {
      final merged = withEndCondition('FREQ=DAILY',
          until: DateTime(2026, 8, 1), count: 5);
      expect(merged.contains('UNTIL='), isTrue);
      expect(merged.contains('COUNT='), isFalse);
    });

    test('no end condition returns the base unchanged', () {
      expect(withEndCondition('FREQ=DAILY'), 'FREQ=DAILY');
    });
  });
}
