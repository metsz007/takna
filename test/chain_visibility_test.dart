import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/notification_service.dart';
import 'package:takna/core/scheduler/scheduler.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/features/reminders/data/reminder_repository.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/reminder_detail_screen.dart';

/// Serves the whole cast to reminderByIdProvider (getById + watchAll). The
/// db/scheduler passed to super are never touched.
class _FakeRepo extends ReminderRepository {
  _FakeRepo(this.all) : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  final List<Reminder> all;

  @override
  Future<Reminder?> getById(String id) async {
    for (final r in all) {
      if (r.id == id) return r;
    }
    return null;
  }

  @override
  Stream<List<Reminder>> watchAll() => Stream.value(all);
}

Reminder _seed(
  String id,
  String title, {
  String? chainedReminderId,
  int? chainDelayMinutes,
}) {
  final created = DateTime(2020, 1, 1);
  return Reminder(
    id: id,
    title: title,
    startDateTime: DateTime.now().add(const Duration(days: 2)),
    timeZone: 'UTC',
    isTemplate: false,
    offsetMinutes: 0,
    snoozeMinutes: 5,
    nagMinutes: 0,
    isEnabled: true,
    isAlarm: true,
    createdAt: created,
    updatedAt: created,
    chainedReminderId: chainedReminderId,
    chainDelayMinutes: chainDelayMinutes,
  );
}

Future<void> _pump(
    WidgetTester tester, List<Reminder> all, String viewId) async {
  // lastFiredProvider → databaseProvider: an in-memory DB so it doesn't open
  // the real file-backed one. No fired rows → the "Last fired" line is absent.
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final router = GoRouter(
    initialLocation: '/detail/$viewId',
    routes: [
      GoRoute(
          path: '/detail/:id',
          builder: (context, state) =>
              ReminderDetailScreen(reminderId: state.pathParameters['id']!)),
      GoRoute(path: '/edit/:id', builder: (context, state) => const SizedBox()),
    ],
  );
  await tester.pumpWidget(ProviderScope(
    overrides: [
      reminderRepositoryProvider.overrideWithValue(_FakeRepo(all)),
      databaseProvider.overrideWithValue(db),
    ],
    child: MaterialApp.router(
      theme: themeFor(Brightness.light),
      routerConfig: router,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
  });

  testWidgets('forward card on the source', (tester) async {
    final x = _seed('x', 'Wake up', chainedReminderId: 'y', chainDelayMinutes: 10);
    final y = _seed('y', 'Take meds');
    await _pump(tester, [x, y], 'x');

    expect(find.text('WHEN DISMISSED'), findsOneWidget);
    expect(find.textContaining('Arms Take meds after 10 min'), findsOneWidget);
  });

  testWidgets('default delay when chainDelayMinutes is null', (tester) async {
    final x = _seed('x', 'Wake up', chainedReminderId: 'y');
    final y = _seed('y', 'Take meds');
    await _pump(tester, [x, y], 'x');

    expect(find.textContaining('Arms Take meds after 5 min'), findsOneWidget);
  });

  testWidgets('reverse hint on the target, no forward card', (tester) async {
    final x = _seed('x', 'Wake up', chainedReminderId: 'y', chainDelayMinutes: 10);
    final y = _seed('y', 'Take meds');
    await _pump(tester, [x, y], 'y');

    expect(find.text('Armed by Wake up'), findsOneWidget);
    expect(find.text('WHEN DISMISSED'), findsNothing);
  });

  testWidgets('no chain → neither element, screen unchanged', (tester) async {
    final z = _seed('z', 'Stretch');
    await _pump(tester, [z], 'z');

    expect(find.text('WHEN DISMISSED'), findsNothing);
    expect(find.textContaining('Armed by'), findsNothing);
    expect(find.text('Stretch'), findsOneWidget);
    expect(find.text('NEXT ALARM'), findsOneWidget);
  });

  testWidgets('stale target → nothing, no throw', (tester) async {
    final x = _seed('x', 'Wake up', chainedReminderId: 'ghost', chainDelayMinutes: 10);
    await _pump(tester, [x], 'x');

    expect(find.text('WHEN DISMISSED'), findsNothing);
    expect(find.text('Wake up'), findsOneWidget);
  });

  testWidgets('self-chain → nothing', (tester) async {
    final x = _seed('x', 'Wake up', chainedReminderId: 'x', chainDelayMinutes: 10);
    await _pump(tester, [x], 'x');

    expect(find.text('WHEN DISMISSED'), findsNothing);
  });
}
