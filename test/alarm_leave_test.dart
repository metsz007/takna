import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/notification_service.dart';
import 'package:takna/core/router/router.dart';
import 'package:takna/core/scheduler/scheduler.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/features/reminders/data/reminder_repository.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/alarm_screen.dart';

class _FakeNotificationService extends NotificationService {
  @override
  Future<void> cancel(int id) async {}
}

class _FakeRepo extends ReminderRepository {
  _FakeRepo(AppDatabase db, NotificationService n) : super(db, Scheduler(db, n));
  @override
  Future<void> snooze(String id, int minutes) async {}
  @override
  Future<void> dismiss(String id) async {}
}

const _channel = MethodChannel('takna/settings');

void main() {
  late List<String> calls;
  late Completer<bool> left;

  Future<void> pump(WidgetTester tester, GoRouter router) async {
    SharedPreferences.setMockInitialValues({});
    calls = [];
    left = Completer<bool>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (c) async {
      calls.add(c.method);
      return c.method == 'leaveAlarm' ? left.future : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final n = _FakeNotificationService();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        notificationServiceProvider.overrideWithValue(n),
        reminderRepositoryProvider.overrideWithValue(_FakeRepo(db, n)),
      ],
      child: MaterialApp.router(
          theme: themeFor(Brightness.light), routerConfig: router),
    ));
    await tester.pump(const Duration(seconds: 2));
  }

  for (final button in ['Dismiss', 'Snooze 5 min', '10 min']) {
    testWidgets('$button hands back natively; home waits until we are gone',
        (tester) async {
      await pump(
          tester,
          GoRouter(initialLocation: '/alarm', routes: [
            GoRoute(path: '/', builder: (_, _) => const Text('HOME')),
            GoRoute(
                path: '/alarm',
                builder: (_, _) => const AlarmScreen(payload: '1|5|rid|Test')),
          ]));
      await tester.tap(find.text(button));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(calls.where((c) => c == 'leaveAlarm'), hasLength(1));
      expect(find.text('HOME'), findsNothing);
      expect(find.text('Dismiss'), findsNothing); // blank: no double tap

      left.complete(true);
      await tester.pumpAndSettle();
      expect(find.byType(AlarmScreen), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
    });
  }

  testWidgets('next alarm rings even if no frame ran since the last one left',
      (tester) async {
    final router = buildRouter(onboarded: true);
    router.go('/alarm', extra: '1|5|rid|First');
    await pump(tester, router);
    expect(find.text('First'), findsOneWidget);
    calls.clear();

    // Backgrounded: both navigations land before any frame.
    router.go('/');
    router.go('/alarm', extra: '2|5|rid|Second');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('Second'), findsOneWidget);
    expect(calls, contains('playAlarm'));
    expect(calls.lastIndexOf('playAlarm'),
        greaterThan(calls.lastIndexOf('stopAlarm')));
  });
}
