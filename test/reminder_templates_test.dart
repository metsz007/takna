import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/notification_service.dart';
import 'package:takna/core/scheduler/scheduler.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/features/reminders/data/reminder_repository.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/add_edit_reminder_screen.dart';
import 'package:takna/features/reminders/presentation/screens/home_screen.dart';

/// Records scheduled reminderIds instead of touching the plugin.
class _FakeNotifications extends NotificationService {
  final scheduled = <String>[];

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
  }) async =>
      scheduled.add(reminderId);
}

/// Serves a fixed reminder for the copy/edit load and captures whatever `_save`
/// writes (mirrors duplicate_reminder_test's harness).
class _FakeRepo extends ReminderRepository {
  _FakeRepo(this.seed) : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  final Reminder? seed;
  Reminder? saved;

  @override
  Future<Reminder?> getById(String id) async => seed;
  @override
  Future<void> save(Reminder r) async => saved = r;
}

Reminder _r({
  required String id,
  required DateTime start,
  bool isTemplate = false,
  bool isEnabled = true,
}) =>
    Reminder(
      id: id,
      title: 't',
      startDateTime: start,
      timeZone: 'UTC',
      offsetMinutes: 0,
      snoozeMinutes: 10,
      nagMinutes: 0,
      isTemplate: isTemplate,
      isEnabled: isEnabled,
      isAlarm: true,
      createdAt: start,
      updatedAt: start,
    );

/// Pushes AddEditReminderScreen over a home route so `context.pop()` on save
/// has somewhere to go, then lets the transition and async `_load` settle.
Future<void> _pumpScreen(
    WidgetTester tester, _FakeRepo repo, Widget screen) async {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, _) => const SizedBox()),
      GoRoute(path: '/x', builder: (_, _) => screen),
    ],
  );
  await tester.pumpWidget(ProviderScope(
    overrides: [reminderRepositoryProvider.overrideWithValue(repo)],
    child: MaterialApp.router(
        theme: themeFor(Brightness.light), routerConfig: router),
  ));
  router.push('/x');
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('scheduler', () {
    late AppDatabase db;
    late _FakeNotifications notifications;
    late Scheduler scheduler;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      notifications = _FakeNotifications();
      scheduler = Scheduler(db, notifications);
    });
    tearDown(() => db.close());

    test('a template is never enabled or scheduled; flipping the flag arms it',
        () async {
      final future = DateTime.now().add(const Duration(days: 1));
      await db.upsert(_r(id: 'normal', start: future));
      await db.upsert(_r(id: 'tmpl', start: future, isTemplate: true));
      await scheduler.reconcile();

      // getEnabled() (the scheduler's DB source) excludes the template.
      final enabled = (await db.getEnabled()).map((r) => r.id).toList();
      expect(enabled, contains('normal'));
      expect(enabled, isNot(contains('tmpl')));
      expect(notifications.scheduled, contains('normal'));
      expect(notifications.scheduled, isNot(contains('tmpl')));

      // The flag, not some incidental field, is what excludes it: flip it off
      // and the same future reminder now schedules.
      notifications.scheduled.clear();
      await db.upsert(_r(id: 'tmpl', start: future, isTemplate: false));
      await scheduler.reconcile();
      expect(notifications.scheduled, contains('tmpl'));
    });
  });

  testWidgets('copy of a template is a fresh, active, non-template reminder',
      (tester) async {
    final seed = _r(
        id: 'tid',
        start: DateTime(2030, 6, 15, 9, 30),
        isTemplate: true,
        isEnabled: true);
    final repo = _FakeRepo(seed);
    await _pumpScreen(
        tester, repo, const AddEditReminderScreen(copyFromId: 'tid'));

    // A copy is a new reminder, not an edit.
    expect(find.text('New reminder'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(repo.saved, isNotNull);
    expect(repo.saved!.isTemplate, isFalse);
    expect(repo.saved!.id, isNot('tid'));
    expect(repo.saved!.isEnabled, isTrue);
  });

  testWidgets('initialTemplate:true saves the template flag', (tester) async {
    final repo = _FakeRepo(null);
    await _pumpScreen(
        tester, repo, const AddEditReminderScreen(initialTemplate: true));

    await tester.enterText(find.byType(TextField).first, 'Gym routine');
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(repo.saved, isNotNull);
    expect(repo.saved!.isTemplate, isTrue);
  });

  testWidgets('editing a template preserves the flag on save', (tester) async {
    final seed = _r(id: 'tid', start: DateTime(2030, 6, 15, 9, 30), isTemplate: true);
    final repo = _FakeRepo(seed);
    await _pumpScreen(
        tester, repo, const AddEditReminderScreen(reminderId: 'tid'));

    expect(find.text('Edit reminder'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(repo.saved, isNotNull);
    expect(repo.saved!.isTemplate, isTrue);
  });

  testWidgets('converting a template back to a reminder writes the flag off',
      (tester) async {
    // A tall viewport so the whole form (segment + header Save) fits without
    // scrolling — the "Save as template" card sits near the bottom.
    tester.view.physicalSize = const Size(1200, 4200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final seed = _r(id: 'tid', start: DateTime(2030, 6, 15, 9, 30), isTemplate: true);
    final repo = _FakeRepo(seed);
    await _pumpScreen(
        tester, repo, const AddEditReminderScreen(reminderId: 'tid'));

    // Flip the "Save as template" segmented control to "Reminder".
    await tester.tap(find.text('Reminder'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(repo.saved, isNotNull);
    expect(repo.saved!.isTemplate, isFalse);
  });

  testWidgets('home hides templates', (tester) async {
    final future = DateTime.now().add(const Duration(hours: 2));
    final list = [
      _r(id: 'normal', start: future).copyWith(title: 'Normal reminder'),
      _r(id: 'tmpl', start: future, isTemplate: true).copyWith(title: 'My template'),
    ];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        remindersStreamProvider.overrideWith((ref) => Stream.value(list)),
        reliabilityProvider
            .overrideWith((ref) async => const ReliabilityStatus(true, true)),
        pausedUntilProvider.overrideWith((ref) async => null),
      ],
      child: MaterialApp(
        theme: themeFor(Brightness.light),
        home: const HomeScreen(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('My template'), findsNothing);
    expect(find.text('Normal reminder'), findsWidgets);
  });
}
