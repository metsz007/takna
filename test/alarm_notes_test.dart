import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/notification_service.dart';
import 'package:takna/core/scheduler/scheduler.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/features/reminders/data/reminder_repository.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/alarm_screen.dart';

/// getById returns a reminder carrying [_notes] (so the ring screen renders
/// them under the title, or not); snooze records calls so the controls-reachable
/// case can assert it. db/scheduler passed to super are never touched.
class _FakeRepo extends ReminderRepository {
  _FakeRepo(this._notes) : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  final String? _notes;
  final calls = <({String id, int minutes})>[];
  final dismissed = <String>[];

  @override
  Future<void> snooze(String id, int minutes) async =>
      calls.add((id: id, minutes: minutes));

  @override
  Future<void> dismiss(String id) async => dismissed.add(id);

  @override
  Future<Reminder?> getById(String id) async {
    final now = DateTime(2026, 7, 7, 9);
    return Reminder(
      id: id,
      title: 'Take pills',
      notes: _notes,
      startDateTime: now,
      timeZone: 'UTC',
      isTemplate: false,
      offsetMinutes: 0,
      snoozeMinutes: 5,
      nagMinutes: 0,
      isEnabled: true,
      isAlarm: true,
      createdAt: now,
      updatedAt: now,
    );
  }
}

class _FakeScheduler extends Scheduler {
  _FakeScheduler(super.db, super.notifications);
  int reconciles = 0;
  @override
  Future<void> reconcile() async => reconciles++;
}

class _FakeNotificationService extends NotificationService {
  @override
  Future<void> cancel(int id) async {}
}

/// Pumps the ring screen for a reminder whose notes are [notes], flushes the
/// re-cancel timer, then lets the async getById resolve so _notes is set.
Future<_FakeRepo> _pump(WidgetTester tester, {required String? notes}) async {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
          const MethodChannel('takna/settings'), (_) async => null);
  addTearDown(() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('takna/settings'), null));

  final repo = _FakeRepo(notes);
  final scheduler = _FakeScheduler(AppDatabase(), _FakeNotificationService());
  final router = GoRouter(
    initialLocation: '/alarm',
    routes: [
      GoRoute(path: '/', builder: (context, state) => const SizedBox()),
      GoRoute(
          path: '/alarm',
          builder: (context, state) =>
              const AlarmScreen(payload: '0|5|rid|Take pills')),
    ],
  );

  await tester.pumpWidget(ProviderScope(
    overrides: [
      notificationServiceProvider.overrideWithValue(_FakeNotificationService()),
      reminderRepositoryProvider.overrideWithValue(repo),
      schedulerProvider.overrideWithValue(scheduler),
    ],
    child: MaterialApp.router(
      theme: themeFor(Brightness.light),
      routerConfig: router,
    ),
  ));

  // Flush the 2s one-shot re-cancel timer, then let getById resolve.
  await tester.pump(const Duration(seconds: 2));
  await tester.pump();
  return repo;
}

void main() {
  testWidgets('notes render under the title', (tester) async {
    await _pump(tester, notes: 'Two tablets with water');

    expect(find.text('Two tablets with water'), findsOneWidget);
    expect(find.text('Take pills'), findsOneWidget);
  });

  testWidgets('null notes render nothing (fail-safe title-only screen)',
      (tester) async {
    await _pump(tester, notes: null);

    expect(find.textContaining('tablets'), findsNothing);
    expect(find.text('Take pills'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
    expect(find.text('Snooze 5 min'), findsOneWidget);
  });

  testWidgets('blank/whitespace notes render nothing', (tester) async {
    await _pump(tester, notes: '   ');

    // The title still shows; no extra note widget beyond title/eyebrow.
    expect(find.text('Take pills'), findsOneWidget);
    expect(find.text('   '), findsNothing);
  });

  testWidgets('controls stay reachable with a long note', (tester) async {
    final longNote = 'Take the medication exactly as prescribed. ' * 10;
    final repo = await _pump(tester, notes: longNote);

    expect(find.text('Snooze 5 min'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);

    await tester.tap(find.text('Snooze 5 min'));
    await tester.pumpAndSettle();

    expect(repo.calls, [(id: 'rid', minutes: 5)]);
  });
}
