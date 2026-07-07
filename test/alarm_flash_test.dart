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

/// Records snooze/dismiss instead of touching db/scheduler (same as the speak
/// test). The db/scheduler passed to super are never exercised.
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

/// Records every MethodCall the native takna/settings channel receives so the
/// setTorch blink can be asserted (mirrors alarm_challenge_test's recorder).
List<MethodCall> _mockChannels(WidgetTester tester) {
  final native = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'),
      (_) async => 1);
  messenger.setMockMethodCallHandler(const MethodChannel('takna/settings'),
      (call) async {
    native.add(call);
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(
        const MethodChannel('flutter_tts'), null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('takna/settings'), null);
  });
  return native;
}

/// Pumps AlarmScreen and lets the async pref read resolve (which registers the
/// flash timer when enabled), without yet advancing a full flash beat.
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
  // Resolve SharedPreferences.getInstance so the flash Timer is scheduled.
  await tester.pump();
}

Iterable<MethodCall> _torch(List<MethodCall> calls) =>
    calls.where((c) => c.method == 'setTorch');

void main() {
  testWidgets('enabled → screen pulses', (tester) async {
    SharedPreferences.setMockInitialValues({'flashOnRing': true});
    _mockChannels(tester);
    await _pump(tester);

    // Only present when the feature is on.
    expect(find.byType(AnimatedOpacity), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 700)); // first beat → on
    expect(tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0.5);

    await tester.pump(const Duration(milliseconds: 700)); // second beat → off
    expect(tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0.0);

    // Let the 2s re-cancel one-shot from initState fire (else it's a pending
    // timer at teardown); the periodic flash timer is disposed automatically.
    await tester.pump(const Duration(milliseconds: 700));
  });

  testWidgets('enabled → torch blinks on the same beat', (tester) async {
    SharedPreferences.setMockInitialValues({'flashOnRing': true});
    final native = _mockChannels(tester);
    await _pump(tester);

    await tester.pump(const Duration(milliseconds: 2100)); // 3 beats, past the 2s one-shot

    final torch = _torch(native).toList();
    expect(torch.any((c) => (c.arguments as Map)['on'] == true), isTrue);
    expect(torch.any((c) => (c.arguments as Map)['on'] == false), isTrue);
  });

  testWidgets('disabled → nothing flashes', (tester) async {
    SharedPreferences.setMockInitialValues({'flashOnRing': false});
    final native = _mockChannels(tester);
    await _pump(tester);

    await tester.pump(const Duration(seconds: 2));

    expect(find.byType(AnimatedOpacity), findsNothing);
    expect(_torch(native), isEmpty);
    // Fail-safe: identical to today's ring screen.
    expect(find.text('Take meds'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
  });

  testWidgets('dismiss turns the torch off + stops the pulse', (tester) async {
    SharedPreferences.setMockInitialValues({'flashOnRing': true});
    final native = _mockChannels(tester);
    await _pump(tester);

    await tester.pump(const Duration(milliseconds: 700)); // one beat
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();

    // The last torch command on teardown leaves the LED off.
    expect((_torch(native).last.arguments as Map)['on'], false);

    // No further setTorch arrives after unmount (the timer is cancelled).
    final after = _torch(native).length;
    await tester.pump(const Duration(seconds: 2));
    expect(_torch(native).length, after);
  });
}
