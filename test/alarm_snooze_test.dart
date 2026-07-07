import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/notification_service.dart';
import 'package:takna/core/scheduler/scheduler.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/features/reminders/data/reminder_repository.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/alarm_screen.dart';

/// Records snooze(id, minutes) instead of touching db/scheduler. The db and
/// scheduler passed to super are never used (snooze is fully overridden).
class _FakeRepo extends ReminderRepository {
  _FakeRepo() : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  final calls = <({String id, int minutes})>[];

  @override
  Future<void> snooze(String id, int minutes) async =>
      calls.add((id: id, minutes: minutes));
}

/// No-op service so initState's `cancel` never hits the notifications plugin.
class _FakeNotificationService extends NotificationService {
  @override
  Future<void> cancel(int id) async {}
}

Future<_FakeRepo> _pump(WidgetTester tester,
    {Map<String, Object> prefs = const {}}) async {
  // Seed the snooze-preset prefs before AlarmScreen's initState reads them.
  SharedPreferences.setMockInitialValues(prefs);
  // AlarmScreen drives the native alarm sound over MethodChannel.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
          const MethodChannel('takna/settings'), (_) async => null);
  addTearDown(() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('takna/settings'), null));

  final repo = _FakeRepo();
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
    ],
    child: MaterialApp.router(
      theme: themeFor(Brightness.light),
      routerConfig: router,
    ),
  ));

  // Flush the 2s one-shot re-cancel timer while still mounted.
  await tester.pump(const Duration(seconds: 2));
  return repo;
}

void main() {
  testWidgets('custom presets render and fire (25 min → snooze 25)',
      (tester) async {
    final repo = await _pump(tester,
        prefs: {'snoozePreset1': 20, 'snoozePreset2': 25, 'snoozePreset3': 45});

    expect(find.text('20 min'), findsOneWidget);
    expect(find.text('25 min'), findsOneWidget);
    expect(find.text('45 min'), findsOneWidget);

    await tester.tap(find.text('25 min'));
    await tester.pumpAndSettle();

    expect(repo.calls, [(id: 'rid', minutes: 25)]);
  });

  testWidgets('out-of-range presets clamp to 1–720', (tester) async {
    final repo = await _pump(tester,
        prefs: {'snoozePreset3': 9999, 'snoozePreset1': 0});

    // 0 → 1, unset preset2 → default 10, 9999 → 720.
    expect(find.text('1 min'), findsOneWidget);
    expect(find.text('720 min'), findsOneWidget);

    await tester.tap(find.text('720 min'));
    await tester.pumpAndSettle();

    expect(repo.calls, [(id: 'rid', minutes: 720)]);
  });

  testWidgets('unset prefs fall back to legacy 5 / 10 / 30 (30 min → snooze 30)',
      (tester) async {
    final repo = await _pump(tester);

    expect(find.text('5 min'), findsOneWidget);
    expect(find.text('10 min'), findsOneWidget);
    expect(find.text('30 min'), findsOneWidget);

    await tester.tap(find.text('30 min'));
    await tester.pumpAndSettle();

    expect(repo.calls, [(id: 'rid', minutes: 30)]);
  });

  testWidgets('big button keeps the saved default (Snooze 5 min → snooze 5)',
      (tester) async {
    final repo = await _pump(tester);

    await tester.tap(find.text('Snooze 5 min'));
    await tester.pumpAndSettle();

    expect(repo.calls, [(id: 'rid', minutes: 5)]);
  });
}
