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
import 'package:takna/core/theme/widgets.dart';
import 'package:takna/features/reminders/data/reminder_repository.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/home_screen.dart';

/// Serves a fixed reminder list to the home stream and records the two batch
/// calls. db/scheduler passed to super are never touched (batch methods are
/// overridden). Copies the detail_snooze_test harness shape.
class _FakeRepo extends ReminderRepository {
  _FakeRepo(this.seeds) : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  final List<Reminder> seeds;

  List<String>? deletedIds;
  ({List<String> ids, bool enabled})? enabledCall;

  @override
  Stream<List<Reminder>> watchAll() => Stream.value(seeds);
  @override
  Future<List<Reminder>> getAll() async => seeds;

  @override
  Future<void> deleteMany(List<String> ids) async => deletedIds = ids;
  @override
  Future<void> setEnabledMany(List<String> ids, bool enabled) async =>
      enabledCall = (ids: ids, enabled: enabled);
}

Reminder _r(String id, String title,
    {required Duration inFuture, bool enabled = true}) {
  final created = DateTime(2020, 1, 1);
  return Reminder(
    id: id,
    title: title,
    startDateTime: DateTime.now().add(inFuture),
    timeZone: 'UTC',
    isTemplate: false,
    offsetMinutes: 0,
    snoozeMinutes: 5,
    nagMinutes: 0,
    isEnabled: enabled,
    isAlarm: true,
    createdAt: created,
    updatedAt: created,
  );
}

/// 'Hero' is the soonest enabled row (becomes the hero card, appears twice) and
/// is never touched. The interacted rows fire later so each title is a single
/// widget (row only).
List<Reminder> _seeds() => [
      _r('hero', 'Hero', inFuture: const Duration(minutes: 1)),
      _r('a', 'Alpha', inFuture: const Duration(hours: 2)),
      _r('b', 'Bravo', inFuture: const Duration(hours: 3)),
      _r('c', 'Charlie', inFuture: const Duration(hours: 4), enabled: false),
    ];

Future<_FakeRepo> _pump(WidgetTester tester, {List<Reminder>? seeds}) async {
  final repo = _FakeRepo(seeds ?? _seeds());
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  // Tall surface so all rows fit on screen (default 800x600 clips the list).
  await tester.binding.setSurfaceSize(const Size(800, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (c, s) => const HomeScreen()),
      GoRoute(
          path: '/detail/:id',
          builder: (c, s) => const Text('DETAIL-SENTINEL')),
      GoRoute(path: '/add', builder: (c, s) => const SizedBox()),
      GoRoute(path: '/history', builder: (c, s) => const SizedBox()),
    ],
  );
  await tester.pumpWidget(ProviderScope(
    overrides: [
      reminderRepositoryProvider.overrideWithValue(repo),
      databaseProvider.overrideWithValue(db),
      // Avoid the permission platform channel; report "reliable".
      reliabilityProvider.overrideWith((ref) async =>
          const ReliabilityStatus(true, true)),
    ],
    child: MaterialApp.router(
      theme: themeFor(Brightness.light),
      routerConfig: router,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return repo;
}

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
  });

  testWidgets('long-press enters selection mode: bar + checkmark', (tester) async {
    await _pump(tester);
    await tester.longPress(find.text('Alpha'));
    await tester.pump();

    expect(find.text('1 selected'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
  });

  testWidgets('tap in selection mode toggles, does not navigate', (tester) async {
    await _pump(tester);
    await tester.longPress(find.text('Alpha'));
    await tester.pump();
    await tester.tap(find.text('Bravo'));
    await tester.pump();

    expect(find.text('2 selected'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsNWidgets(2));
    // tap selected instead of pushing detail.
    expect(find.text('DETAIL-SENTINEL'), findsNothing);
  });

  testWidgets('deselecting the last row exits selection mode', (tester) async {
    await _pump(tester);
    await tester.longPress(find.text('Alpha'));
    await tester.pump();
    expect(find.textContaining('selected'), findsOneWidget);

    await tester.tap(find.text('Alpha')); // deselect the only selection
    await tester.pump();

    expect(find.textContaining('selected'), findsNothing);
    expect(find.byType(TkToggle), findsWidgets); // toggles back
  });

  testWidgets('batch pause routes through the repo', (tester) async {
    final repo = await _pump(tester);
    await tester.longPress(find.text('Alpha'));
    await tester.pump();
    await tester.tap(find.text('Bravo'));
    await tester.pump();

    await tester.tap(find.text('Pause'));
    await tester.pump();

    expect(repo.enabledCall, isNotNull);
    expect(repo.enabledCall!.enabled, isFalse);
    expect(repo.enabledCall!.ids.toSet(), {'a', 'b'});
    expect(find.textContaining('selected'), findsNothing); // bar cleared
  });

  testWidgets('resume when any selected is disabled', (tester) async {
    final repo = await _pump(tester);
    await tester.longPress(find.text('Alpha')); // enabled
    await tester.pump();
    await tester.tap(find.text('Charlie')); // disabled
    await tester.pump();

    expect(find.text('Resume'), findsOneWidget);
    expect(find.text('Pause'), findsNothing);

    await tester.tap(find.text('Resume'));
    await tester.pump();

    expect(repo.enabledCall!.enabled, isTrue);
    expect(repo.enabledCall!.ids.toSet(), {'a', 'c'});
  });

  testWidgets('batch delete confirms then routes', (tester) async {
    final repo = await _pump(tester);
    await tester.longPress(find.text('Alpha'));
    await tester.pump();
    await tester.tap(find.text('Bravo'));
    await tester.pump();

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle(); // dialog transition

    expect(find.text('Delete 2 reminders?'), findsOneWidget);
    // The dialog's confirm (second 'Delete' — bar action + dialog action).
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pump();

    expect(repo.deletedIds, isNotNull);
    expect(repo.deletedIds!.toSet(), {'a', 'b'});
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('cancel in delete dialog records no call', (tester) async {
    final repo = await _pump(tester);
    await tester.longPress(find.text('Alpha'));
    await tester.pump();
    await tester.tap(find.text('Bravo'));
    await tester.pump();

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump();

    expect(repo.deletedIds, isNull);
    expect(find.text('2 selected'), findsOneWidget); // still in selection mode
  });
}
