import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:takna/core/database/database.dart';
import 'package:takna/core/router/router.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/add_edit_reminder_screen.dart';
import 'package:takna/main.dart';

/// Pumps the real router (onboarded → starts on '/') and returns it so tests
/// can call [dispatchShortcut] on it. Overrides keep the home + add screens off
/// the real DB and permission channels.
Future<GoRouter> _pump(WidgetTester tester) async {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  await tester.binding.setSurfaceSize(const Size(800, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final router = buildRouter(onboarded: true);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      databaseProvider.overrideWithValue(db),
      remindersStreamProvider.overrideWith((ref) => Stream.value(<Reminder>[])),
      // Avoid the permission platform channel; report "reliable".
      reliabilityProvider
          .overrideWith((ref) async => const ReliabilityStatus(true, true)),
    ],
    child: MaterialApp.router(
      theme: themeFor(Brightness.light),
      routerConfig: router,
    ),
  ));
  await tester.pumpAndSettle();
  return router;
}

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
  });

  testWidgets('new_reminder opens the add screen in create mode',
      (tester) async {
    final router = await _pump(tester);
    dispatchShortcut('new_reminder', router);
    // Not pumpAndSettle: the add screen autofocuses a field whose cursor
    // blinks forever, so drive the push transition by a fixed duration.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final screen = tester.widget<AddEditReminderScreen>(
        find.byType(AddEditReminderScreen));
    expect(screen.reminderId, isNull); // create mode, not edit
  });

  testWidgets('quick_timer lands on home with plan 17 timer chips',
      (tester) async {
    final router = await _pump(tester);
    dispatchShortcut('quick_timer', router);
    await tester.pumpAndSettle();

    expect(find.text('Timer'), findsOneWidget);
    expect(find.text('10 min'), findsOneWidget);
    expect(find.byType(AddEditReminderScreen), findsNothing);
  });

  testWidgets('an unknown id is a no-op (no throw, stays on home)',
      (tester) async {
    final router = await _pump(tester);
    dispatchShortcut('nope', router);
    await tester.pumpAndSettle();

    expect(router.state.uri.path, '/');
    expect(find.byType(AddEditReminderScreen), findsNothing);
  });
}
