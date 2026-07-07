import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/notification_service.dart';
import 'package:takna/core/scheduler/scheduler.dart';

/// Records scheduled fires instead of touching the plugin (like scheduler_test).
class _FakeNotifications extends NotificationService {
  final scheduled = <String>[];
  final whens = <DateTime>[];

  @override
  Future<void> cancelAll() async {}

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
    scheduled.add(reminderId);
    whens.add(when);
  }
}

Reminder _r({
  required String id,
  String? chainedReminderId,
  int? chainDelayMinutes,
  bool isEnabled = true,
  required DateTime start,
}) =>
    Reminder(
      id: id,
      title: id,
      startDateTime: start,
      timeZone: 'UTC',
      isTemplate: false,
      offsetMinutes: 0,
      snoozeMinutes: 5,
      nagMinutes: 0,
      isEnabled: isEnabled,
      isAlarm: true,
      chainedReminderId: chainedReminderId,
      chainDelayMinutes: chainDelayMinutes,
      createdAt: start,
      updatedAt: start,
    );

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  // A future start so Y stays enabled through a real reconcile (a past
  // one-time would auto-disable and stop being scheduled). t0 truncated to
  // whole seconds — drift stores DateTime as unix seconds, so a microsecond
  // component would not survive the round trip.
  final t0 = DateTime.fromMillisecondsSinceEpoch(
      (DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000);
  final future = t0.add(const Duration(days: 1));

  test('dismiss arms the target snooze at dismiss-time + delay', () async {
    await db.upsert(_r(id: 'X', chainedReminderId: 'Y', chainDelayMinutes: 5, start: future));
    await db.upsert(_r(id: 'Y', start: future));

    await db.setDismissedUntil('X', t0);

    final y = (await db.getById('Y'))!;
    expect(y.snoozedUntil!.difference(t0.add(const Duration(minutes: 5))).inSeconds.abs(),
        lessThan(1));
    expect((await db.getById('X'))!.dismissedUntil, t0);
  });

  test('null delay defaults to 5 minutes', () async {
    await db.upsert(_r(id: 'X', chainedReminderId: 'Y', chainDelayMinutes: null, start: future));
    await db.upsert(_r(id: 'Y', start: future));

    await db.setDismissedUntil('X', t0);

    final y = (await db.getById('Y'))!;
    expect(y.snoozedUntil!.difference(t0.add(const Duration(minutes: 5))).inSeconds.abs(),
        lessThan(1));
  });

  test('no chain → target not armed', () async {
    await db.upsert(_r(id: 'X', chainedReminderId: null, start: future));
    await db.upsert(_r(id: 'Y', start: future));

    await db.setDismissedUntil('X', t0);

    expect((await db.getById('Y'))!.snoozedUntil, isNull);
  });

  test('missing target is a no-op (still records the dismiss)', () async {
    await db.upsert(_r(id: 'X', chainedReminderId: 'ghost', chainDelayMinutes: 5, start: future));

    await db.setDismissedUntil('X', t0); // must not throw

    expect((await db.getById('X'))!.dismissedUntil, t0);
  });

  test('self-chain is a no-op', () async {
    await db.upsert(_r(id: 'X', chainedReminderId: 'X', chainDelayMinutes: 5, start: future));

    await db.setDismissedUntil('X', t0);

    expect((await db.getById('X'))!.snoozedUntil, isNull);
  });

  test('clear (until == null) never arms', () async {
    await db.upsert(_r(id: 'X', chainedReminderId: 'Y', chainDelayMinutes: 5, start: future));
    await db.upsert(_r(id: 'Y', start: future));

    await db.setDismissedUntil('X', null);

    expect((await db.getById('Y'))!.snoozedUntil, isNull);
  });

  test('armed fire is scheduled by a real reconcile (scheduler untouched)', () async {
    await db.upsert(_r(id: 'X', chainedReminderId: 'Y', chainDelayMinutes: 5, start: future));
    await db.upsert(_r(id: 'Y', start: future));

    await db.setDismissedUntil('X', t0);
    final armedAt = (await db.getById('Y'))!.snoozedUntil!;

    final notifications = _FakeNotifications();
    await Scheduler(db, notifications).reconcile();

    // Y is scheduled at its armed snooze time.
    final i = notifications.scheduled.indexOf('Y');
    expect(i, isNot(-1));
    expect(notifications.whens.contains(armedAt), isTrue);
  });
}
