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

  @override
  Future<void> snooze(String id, int minutes) async {}

  @override
  Future<void> dismiss(String id) async {}
}

/// No-op service so initState's `cancel` never hits the notifications plugin.
class _FakeNotificationService extends NotificationService {
  @override
  Future<void> cancel(int id) async {}
}

/// Records every (method, args) the flutter_tts plugin channel receives, and
/// stubs the native takna/settings channel (as alarm_snooze/alarm_dismiss do).
List<MethodCall> _mockChannels(WidgetTester tester) {
  final tts = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'),
      (call) async {
    tts.add(call);
    return 1; // speak/stop return 1 on success
  });
  messenger.setMockMethodCallHandler(
      const MethodChannel('takna/settings'), (_) async => null);
  addTearDown(() {
    messenger.setMockMethodCallHandler(
        const MethodChannel('flutter_tts'), null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('takna/settings'), null);
  });
  return tts;
}

/// Pumps AlarmScreen and lets the async pref read register the speak timer,
/// without yet advancing past the 1.2s delay.
Future<void> _pump(WidgetTester tester) async {
  final router = GoRouter(
    initialLocation: '/alarm',
    routes: [
      GoRoute(path: '/', builder: (context, state) => const SizedBox()),
      GoRoute(
          path: '/alarm',
          builder: (context, state) =>
              const AlarmScreen(payload: '0|5|rid|Take meds')),
    ],
  );
  await tester.pumpWidget(ProviderScope(
    overrides: [
      notificationServiceProvider.overrideWithValue(_FakeNotificationService()),
      reminderRepositoryProvider.overrideWithValue(_FakeRepo()),
    ],
    child: MaterialApp.router(
      theme: themeFor(Brightness.light),
      routerConfig: router,
    ),
  ));
  // Resolve SharedPreferences.getInstance so the speak Timer is scheduled.
  await tester.pump();
}

void main() {
  testWidgets('enabled → speaks the title once', (tester) async {
    SharedPreferences.setMockInitialValues({'speakTitle': true});
    final tts = _mockChannels(tester);
    await _pump(tester);

    await tester.pump(const Duration(seconds: 2)); // past the 1.2s delay

    final speaks = tts.where((c) => c.method == 'speak').toList();
    expect(speaks, hasLength(1));
    expect(speaks.single.arguments, 'Take meds');
  });

  testWidgets('disabled → never speaks', (tester) async {
    SharedPreferences.setMockInitialValues({'speakTitle': false});
    final tts = _mockChannels(tester);
    await _pump(tester);

    await tester.pump(const Duration(seconds: 2));

    expect(tts.where((c) => c.method == 'speak'), isEmpty);
  });

  testWidgets('stops on dismiss', (tester) async {
    SharedPreferences.setMockInitialValues({'speakTitle': true});
    final tts = _mockChannels(tester);
    await _pump(tester);

    await tester.pump(const Duration(seconds: 2)); // let it speak
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();

    expect(tts.where((c) => c.method == 'stop'), isNotEmpty);
  });

  testWidgets('exit before the delay is silent', (tester) async {
    SharedPreferences.setMockInitialValues({'speakTitle': true});
    final tts = _mockChannels(tester);
    await _pump(tester);

    // Snooze *before* the 1.2s timer fires — the pending utterance is cancelled.
    await tester.tap(find.text('Snooze 5 min'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2)); // would-be fire time

    expect(tts.where((c) => c.method == 'speak'), isEmpty);
  });
}
