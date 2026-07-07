import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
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
import 'package:takna/features/reminders/domain/recurrence.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/add_edit_reminder_screen.dart';
import 'package:takna/features/reminders/presentation/screens/alarm_screen.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Serves a fixed reminder carrying [_checklist] to the ring screen; snooze
/// records calls so SAFETY can assert the controls are never gated.
class _RingRepo extends ReminderRepository {
  _RingRepo(this._checklist) : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  final String? _checklist;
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
      checklist: _checklist,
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
  @override
  Future<void> reconcile() async {}
}

class _FakeNotificationService extends NotificationService {
  @override
  Future<void> cancel(int id) async {}
}

/// Pumps the ring screen for a reminder whose checklist is [checklist], flushes
/// the re-cancel timer, then lets the async getById resolve so _checklist is set.
Future<_RingRepo> _pumpRing(WidgetTester tester,
    {required String? checklist}) async {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
          const MethodChannel('takna/settings'), (_) async => null);
  addTearDown(() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('takna/settings'), null));

  final repo = _RingRepo(checklist);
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

/// Captures whatever `_save` writes and serves [seed] for the edit load.
class _EditRepo extends ReminderRepository {
  _EditRepo(this.seed) : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  final Reminder? seed;
  Reminder? saved;

  @override
  Future<Reminder?> getById(String id) async => seed;
  @override
  Future<void> save(Reminder r) async => saved = r;
}

Future<_EditRepo> _pumpEdit(WidgetTester tester,
    {required Reminder? seed, required bool isEdit}) async {
  final repo = _EditRepo(seed);
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (context, state) => const SizedBox()),
      GoRoute(
          path: '/edit',
          builder: (context, state) => AddEditReminderScreen(
              reminderId: isEdit ? 'rid' : null)),
    ],
  );
  await tester.pumpWidget(ProviderScope(
    overrides: [reminderRepositoryProvider.overrideWithValue(repo)],
    child: MaterialApp.router(
      theme: themeFor(Brightness.light),
      routerConfig: router,
    ),
  ));
  router.push('/edit');
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return repo;
}

// Renders the ring's checklist icon/text row for the item at the given text.
Icon _iconBefore(WidgetTester tester, String itemText) {
  final row = find.ancestor(
      of: find.text(itemText), matching: find.byType(Row));
  return tester.widget<Icon>(
      find.descendant(of: row.first, matching: find.byType(Icon)).first);
}

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('checklistItems()', () {
    test('null and empty → []', () {
      expect(checklistItems(null), isEmpty);
      expect(checklistItems(''), isEmpty);
    });
    test('splits lines', () {
      expect(checklistItems('Pill A\nPill B'), ['Pill A', 'Pill B']);
    });
    test('trims and drops blanks', () {
      expect(checklistItems('  A \n\n B \n'), ['A', 'B']);
    });
  });

  test('DB round-trip: checklist column stores and reads back', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final now = DateTime(2026, 7, 7, 9);
    await db.into(db.reminders).insert(RemindersCompanion.insert(
          id: 'x',
          title: 't',
          startDateTime: now,
          timeZone: 'UTC',
          createdAt: now,
          updatedAt: now,
          checklist: const Value('Pill A\nPill B'),
        ));
    await db.into(db.reminders).insert(RemindersCompanion.insert(
          id: 'y',
          title: 't2',
          startDateTime: now,
          timeZone: 'UTC',
          createdAt: now,
          updatedAt: now,
        ));
    expect((await db.getById('x'))!.checklist, 'Pill A\nPill B');
    expect((await db.getById('y'))!.checklist, isNull);
    await db.close();
  });

  testWidgets('edit shows seeded checklist and round-trips on save',
      (tester) async {
    final now = DateTime(2030, 1, 1, 9);
    final seed = Reminder(
      id: 'rid',
      title: 'Meds',
      checklist: 'Pill A\nPill B',
      startDateTime: now,
      timeZone: 'UTC',
      isTemplate: false,
      offsetMinutes: 0,
      snoozeMinutes: 5,
      nagMinutes: 0,
      isEnabled: true,
      isAlarm: true,
      createdAt: DateTime(2020, 1, 1),
      updatedAt: DateTime(2020, 1, 1),
    );
    final repo = await _pumpEdit(tester, seed: seed, isEdit: true);

    // The field shows the two lines (as one multi-line value).
    expect(find.text('Pill A\nPill B'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(repo.saved!.checklist, 'Pill A\nPill B');
  });

  testWidgets('create-mode save with blank checklist → null', (tester) async {
    final repo = await _pumpEdit(tester, seed: null, isEdit: false);

    await tester.enterText(find.byType(TextField).first, 'A title');
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(repo.saved, isNotNull);
    expect(repo.saved!.checklist, isNull);
  });

  testWidgets('ring renders checklist items and toggles a tick', (tester) async {
    await _pumpRing(tester, checklist: 'Pill A\nPill B');

    expect(find.text('Pill A'), findsOneWidget);
    expect(find.text('Pill B'), findsOneWidget);
    // Starts unticked.
    expect(_iconBefore(tester, 'Pill A').icon, Icons.radio_button_unchecked);

    // Tap toggles on.
    await tester.tap(find.text('Pill A'));
    await tester.pump();
    expect(_iconBefore(tester, 'Pill A').icon, Icons.check_circle);
    final ticked = tester.widget<Text>(find.text('Pill A'));
    expect(ticked.style!.decoration, TextDecoration.lineThrough);

    // Second tap clears it.
    await tester.tap(find.text('Pill A'));
    await tester.pump();
    expect(_iconBefore(tester, 'Pill A').icon, Icons.radio_button_unchecked);
  });

  testWidgets('SAFETY: controls stay reachable with a checklist present',
      (tester) async {
    final repo = await _pumpRing(tester, checklist: 'Pill A\nPill B');

    expect(find.text('Snooze 5 min'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);

    await tester.tap(find.text('Snooze 5 min'));
    await tester.pumpAndSettle();
    expect(repo.calls, [(id: 'rid', minutes: 5)]);
  });

  testWidgets('no checklist → nothing extra renders', (tester) async {
    await _pumpRing(tester, checklist: null);

    expect(find.text('Pill A'), findsNothing);
    expect(find.text('Take pills'), findsOneWidget);
    expect(find.text('Snooze 5 min'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
  });
}
