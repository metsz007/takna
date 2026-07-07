import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/notification_service.dart';
import 'package:takna/core/scheduler/scheduler.dart';
import 'package:takna/features/reminders/data/reminder_repository.dart';
import 'package:takna/features/reminders/domain/recurrence.dart';

/// Records the fire times scheduled onto the OS queue (same shape as the
/// skip/scheduler-test fakes).
class _FakeNotifications extends NotificationService {
  final scheduledWhen = <DateTime>[];

  @override
  Future<void> cancelAll() async => scheduledWhen.clear();

  @override
  Future<void> schedule({
    required int id,
    required String title,
    String? body,
    required DateTime when,
    required int snoozeMinutes,
    required String reminderId,
    bool isAlarm = true,
    String? soundKey,
  }) async {
    scheduledWhen.add(when);
  }
}

Reminder _r({
  required String id,
  String? rrule,
  required DateTime start,
  String? movedDates,
}) =>
    Reminder(
      id: id,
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
      snoozedUntil: null,
      movedDates: movedDates,
      createdAt: start,
      updatedAt: start,
    );

void main() {
  final start = DateTime(2026, 7, 1, 9, 0);
  final after = DateTime(2026, 7, 4, 12, 0);

  group('codec', () {
    test('round trip preserves the map', () {
      const a = 1000, b = 2000, c = 3000, d = 4000;
      expect(decodeMoves(encodeMoves({a: b, c: d})), {a: b, c: d});
    });

    test('null decodes to empty', () {
      expect(decodeMoves(null), isEmpty);
    });
  });

  group('inject (pure)', () {
    test('future→future: original omitted, moved present, still 4 & sorted', () {
      final full =
          nextOccurrences(_r(id: 'x', rrule: 'FREQ=DAILY', start: start), after, 4);
      // Move the 2nd upcoming occurrence +7h.
      final orig = full[1];
      final moved = orig.add(const Duration(hours: 7));
      final r = _r(
          id: 'x',
          rrule: 'FREQ=DAILY',
          start: start,
          movedDates: encodeMoves(
              {orig.millisecondsSinceEpoch: moved.millisecondsSinceEpoch}));

      final occ = nextOccurrences(r, after, 4);
      expect(occ.length, 4, reason: 'window still fills to count');
      expect(occ, isNot(contains(orig)), reason: 'original dropped (EXDATE)');
      expect(occ, contains(moved), reason: 'relocated instant injected (RDATE)');
      // Ascending order preserved by the merge.
      for (var i = 1; i < occ.length; i++) {
        expect(occ[i].isAfter(occ[i - 1]), isTrue);
      }
    });

    test('past→future (lookback): moved instant appears though original is past',
        () {
      // Move today's occurrence forward within the same day, and set `after`
      // between the original time and the moved time. The RRULE would never
      // emit the past original, but the stored value is injected anyway.
      final full =
          nextOccurrences(_r(id: 'x', rrule: 'FREQ=DAILY', start: start), start, 3);
      final orig = full.first; // e.g. 2026-07-01 09:00
      final moved = orig.add(const Duration(hours: 6)); // 15:00 same day
      final between = orig.add(const Duration(hours: 3)); // 12:00 — after orig
      final r = _r(
          id: 'x',
          rrule: 'FREQ=DAILY',
          start: start,
          movedDates: encodeMoves(
              {orig.millisecondsSinceEpoch: moved.millisecondsSinceEpoch}));

      final occ = nextOccurrences(r, between, 3);
      expect(occ, contains(moved),
          reason: 'moved instant survives even though its origin is < after');
      expect(occ.first, moved, reason: 'injected value sorts before next day');
    });

    test('others untouched: unmoved tail identical (minus orig, plus new)', () {
      final full =
          nextOccurrences(_r(id: 'x', rrule: 'FREQ=DAILY', start: start), after, 5);
      final orig = full[1];
      final moved = orig.add(const Duration(hours: 7));
      final r = _r(
          id: 'x',
          rrule: 'FREQ=DAILY',
          start: start,
          movedDates: encodeMoves(
              {orig.millisecondsSinceEpoch: moved.millisecondsSinceEpoch}));

      final expected = ([...full.where((d) => d != orig), moved]..sort());
      expect(nextOccurrences(r, after, 5), expected);
    });
  });

  group('upcomingWithSkips flags the move', () {
    test('relocated row carries new at + original movedFrom', () {
      final full =
          nextOccurrences(_r(id: 'x', rrule: 'FREQ=DAILY', start: start), after, 4);
      final orig = full[1];
      final moved = orig.add(const Duration(hours: 7));
      final r = _r(
          id: 'x',
          rrule: 'FREQ=DAILY',
          start: start,
          movedDates: encodeMoves(
              {orig.millisecondsSinceEpoch: moved.millisecondsSinceEpoch}));

      final rows = upcomingWithSkips(r, after, 4);
      final movedRow = rows.firstWhere((o) => o.movedFrom != null);
      expect(movedRow.at, moved);
      expect(movedRow.movedFrom, orig);
      // Unrelated rows have no move.
      expect(rows.where((o) => o.movedFrom == null).length, 3);
    });
  });

  group('repository + reconcile', () {
    late AppDatabase db;
    late _FakeNotifications notifications;
    late ReminderRepository repo;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      notifications = _FakeNotifications();
      repo = ReminderRepository(db, Scheduler(db, notifications));
    });
    tearDown(() => db.close());

    test('move persists the pair and reconcile schedules new, not original',
        () async {
      final s = DateTime.now().subtract(const Duration(days: 10));
      await db.upsert(
          _r(id: 'd', rrule: 'FREQ=DAILY', start: DateTime(s.year, s.month, s.day, 9)));
      final orig =
          nextOccurrences((await db.getById('d'))!, DateTime.now(), 1).first;
      final to = orig.add(const Duration(hours: 3));

      await repo.move('d', orig, to);

      final stored = (await db.getById('d'))!;
      expect(decodeMoves(stored.movedDates),
          {orig.millisecondsSinceEpoch: to.millisecondsSinceEpoch});
      expect(notifications.scheduledWhen, contains(to));
      expect(notifications.scheduledWhen, isNot(contains(orig)));
    });

    test('move on a one-time reminder writes nothing', () async {
      await db.upsert(_r(id: 'o', start: DateTime.now().add(const Duration(days: 1))));
      await repo.move('o', DateTime.now().add(const Duration(days: 1)),
          DateTime.now().add(const Duration(days: 2)));
      expect((await db.getById('o'))!.movedDates, isNull);
    });

    test('unmove restores the original to the queue and clears the pair',
        () async {
      final s = DateTime.now().subtract(const Duration(days: 10));
      await db.upsert(
          _r(id: 'd', rrule: 'FREQ=DAILY', start: DateTime(s.year, s.month, s.day, 9)));
      final orig =
          nextOccurrences((await db.getById('d'))!, DateTime.now(), 1).first;
      final to = orig.add(const Duration(hours: 3));

      await repo.move('d', orig, to);
      expect(notifications.scheduledWhen, isNot(contains(orig)));

      await repo.unmove('d', orig);
      expect(decodeMoves((await db.getById('d'))!.movedDates), isEmpty);
      expect(notifications.scheduledWhen, contains(orig));
      expect(notifications.scheduledWhen, isNot(contains(to)));
    });
  });

  test('old backups (no movedDates key) decode with a null column', () {
    final row = _r(id: 'a', rrule: 'FREQ=DAILY', start: start).toJson()
      ..remove('movedDates');
    expect(Reminder.fromJson(row).movedDates, isNull);
  });
}
