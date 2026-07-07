import 'package:flutter_test/flutter_test.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/features/reminders/presentation/screens/home_screen.dart';

Reminder _r({required String title, String? notes}) => Reminder(
      id: 'a',
      title: title,
      notes: notes,
      startDateTime: DateTime(2026, 7, 1, 9),
      timeZone: 'UTC',
      isTemplate: false,
      rruleString: null,
      offsetMinutes: 0,
      snoozeMinutes: 5,
      nagMinutes: 0,
      isEnabled: true,
      isAlarm: true,
      snoozedUntil: null,
      skippedDates: null,
      tag: null,
      createdAt: DateTime(2026, 7, 1, 9),
      updatedAt: DateTime(2026, 7, 1, 9),
    );

void main() {
  group('matchesQuery (pure)', () {
    test('title match, case-insensitive', () {
      expect(matchesQuery(_r(title: 'Take Pills'), 'pill'), isTrue);
      expect(matchesQuery(_r(title: 'Take Pills'), 'PILL'), isTrue);
    });

    test('notes match', () {
      expect(
          matchesQuery(_r(title: 'Meds', notes: 'Two tablets'), 'tablet'),
          isTrue);
    });

    test('null notes never throws', () {
      expect(matchesQuery(_r(title: 'Meds', notes: null), 'anything'), isFalse);
    });

    test('no match', () {
      expect(matchesQuery(_r(title: 'Meds', notes: 'pills'), 'gym'), isFalse);
    });

    test('blank query matches everything', () {
      expect(matchesQuery(_r(title: 'Meds', notes: 'pills'), ''), isTrue);
      expect(matchesQuery(_r(title: 'Meds', notes: 'pills'), '   '), isTrue);
    });

    test('trim + case are normalized', () {
      expect(matchesQuery(_r(title: 'take pills'), '  Pill '), isTrue);
    });
  });
}
