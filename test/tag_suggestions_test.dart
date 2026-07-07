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

/// Captures whatever `_save` writes. Only save is used here (create mode never
/// calls getById), so the db/scheduler passed to super are never touched.
class _FakeRepo extends ReminderRepository {
  _FakeRepo() : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  Reminder? saved;

  @override
  Future<void> save(Reminder r) async => saved = r;
}

Reminder _r({required String id, String? tag, bool isTemplate = false}) => Reminder(
      id: id,
      title: 't',
      startDateTime: DateTime(2030, 1, 1, 9, 0),
      timeZone: 'UTC',
      isTemplate: isTemplate,
      offsetMinutes: 0,
      snoozeMinutes: 5,
      nagMinutes: 0,
      isEnabled: true,
      isAlarm: true,
      tag: tag,
      createdAt: DateTime(2020, 1, 1),
      updatedAt: DateTime(2020, 1, 1),
    );

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  // Pumps `/add` with the given reminder list served by `remindersStreamProvider`
  // and returns the fake repo so tests can assert on the saved reminder. Local
  // (like add_edit_test's pumpDaily) so the private repo type stays off a public API.
  Future<_FakeRepo> pumpAdd(WidgetTester tester, List<Reminder> reminders) async {
    final repo = _FakeRepo();
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (context, state) => const SizedBox()),
        GoRoute(
            path: '/add',
            builder: (context, state) => const AddEditReminderScreen()),
      ],
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        reminderRepositoryProvider.overrideWithValue(repo),
        remindersStreamProvider.overrideWith((ref) => Stream.value(reminders)),
      ],
      child: MaterialApp.router(
        theme: themeFor(Brightness.light),
        routerConfig: router,
      ),
    ));
    router.push('/add');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    return repo;
  }

  testWidgets('chips show distinct existing tags, templates excluded',
      (tester) async {
    await pumpAdd(tester, [
      _r(id: 'a', tag: 'work'),
      _r(id: 'b', tag: 'home'),
      _r(id: 'c', tag: 'work'), // dup collapses
      _r(id: 'd', tag: null), // untagged skipped
      _r(id: 'e', tag: 'archive', isTemplate: true), // template excluded
    ]);

    expect(find.text('work'), findsOneWidget);
    expect(find.text('home'), findsOneWidget);
    expect(find.text('archive'), findsNothing);
  });

  testWidgets('tapping a chip fills the field and saves that tag',
      (tester) async {
    final repo = await pumpAdd(tester, [
      _r(id: 'a', tag: 'work'),
      _r(id: 'b', tag: 'home'),
    ]);

    // A title is required before save.
    await tester.enterText(find.byType(TextField).first, 'Standup');
    await tester.pump();

    await tester.ensureVisible(find.text('work'));
    await tester.pump();
    await tester.tap(find.text('work'));
    await tester.pump();

    // The tag field now reads 'work'.
    final tagField = tester
        .widgetList<TextField>(find.byType(TextField))
        .firstWhere((f) => f.decoration?.hintText == 'Add a tag (optional)');
    expect(tagField.controller!.text, 'work');

    // Save lives in the header at the top; scroll back up to it (negative delta).
    await tester.scrollUntilVisible(find.text('Save'), -200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(repo.saved, isNotNull);
    expect(repo.saved!.tag, 'work');
  });

  testWidgets('no tags → no chip row', (tester) async {
    await pumpAdd(tester, [
      _r(id: 'a', tag: null),
      _r(id: 'b', tag: null),
    ]);

    // The tag field still renders.
    expect(find.text('Add a tag (optional)'), findsOneWidget);
    // But no suggestion chips (the field row has no filled tag text).
    expect(find.byType(Wrap), findsNothing);
  });
}
