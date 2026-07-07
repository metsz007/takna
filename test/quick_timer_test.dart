import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/notification_service.dart';
import 'package:takna/core/scheduler/scheduler.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/features/reminders/data/reminder_repository.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/home_screen.dart';

/// Captures whatever `save` is handed. The db/scheduler passed to super are
/// never touched because save is overridden.
class _FakeRepo extends ReminderRepository {
  _FakeRepo() : super(_db, Scheduler(_db, NotificationService()));
  static final _db = AppDatabase();
  Reminder? saved;

  @override
  Future<void> save(Reminder r) async => saved = r;
}

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
  });

  test('quickTimerReminder builds a one-shot reminder from the create defaults',
      () {
    final fixed = DateTime(2026, 7, 7, 9, 0);
    final r = quickTimerReminder(20, snoozeMinutes: 10, now: fixed);

    expect(r.rruleString, isNull);
    expect(r.offsetMinutes, 0);
    expect(r.isEnabled, isTrue);
    expect(r.isAlarm, isTrue);
    expect(r.nagMinutes, 0);
    expect(r.snoozeMinutes, 10);
    expect(r.title, '20 min timer');
    expect(r.startDateTime, fixed.add(const Duration(minutes: 20)));
    expect(r.createdAt, fixed);
    expect(r.updatedAt, fixed);
    expect(r.id, isNotEmpty);
  });

  // _QuickTimers is private, so exercise it through the public HomeScreen's
  // empty state (which renders the chip row) — proving the tap goes through
  // `save`, not the DB/notification plugin directly.
  testWidgets('tapping a chip saves a one-shot reminder ~20 min ahead',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repo = _FakeRepo();

    await tester.pumpWidget(ProviderScope(
      overrides: [
        reminderRepositoryProvider.overrideWithValue(repo),
        remindersStreamProvider
            .overrideWith((ref) => Stream.value(<Reminder>[])),
      ],
      child: MaterialApp(
        theme: themeFor(Brightness.light),
        home: const HomeScreen(),
      ),
    ));
    await tester.pump(); // let the stream deliver the empty list

    final before = DateTime.now();
    await tester.tap(find.text('20 min'));
    await tester.pump(); // run the async _set (prefs + save)
    await tester.pump(const Duration(seconds: 1));

    expect(repo.saved, isNotNull);
    final r = repo.saved!;
    expect(r.rruleString, isNull);
    final ahead = r.startDateTime.difference(before).inMinutes;
    expect(ahead, inInclusiveRange(19, 21));
  });
}
