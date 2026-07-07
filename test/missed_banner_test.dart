import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/features/reminders/domain/alarm_report.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/home_screen.dart';

Reminder _reminder() {
  final created = DateTime(2020, 1, 1);
  return Reminder(
    id: 'rid',
    title: 'Take pills',
    startDateTime: DateTime.now().add(const Duration(hours: 2)),
    timeZone: 'UTC',
    isTemplate: false,
    offsetMinutes: 0,
    snoozeMinutes: 5,
    nagMinutes: 0,
    isEnabled: true,
    isAlarm: true,
    createdAt: created,
    updatedAt: created,
  );
}

AlarmReport _report(int misses) {
  final now = DateTime.now();
  final missed = [
    for (var i = 0; i < misses; i++)
      MissedAlarm('rid', 'Take pills', now.subtract(Duration(hours: i + 1))),
  ];
  return AlarmReport(const [], const {}, missed, 0);
}

Future<void> _pump(WidgetTester tester,
    {required int misses, DateTime? pausedUntil}) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [
      remindersStreamProvider.overrideWith((ref) => Stream.value([_reminder()])),
      reliabilityProvider
          .overrideWith((ref) async => const ReliabilityStatus(true, true)),
      pausedUntilProvider.overrideWith((ref) async => pausedUntil),
      alarmReportProvider.overrideWith((ref) async => _report(misses)),
    ],
    child: MaterialApp(
      theme: themeFor(Brightness.light),
      home: const HomeScreen(),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('misses → banner with count', (tester) async {
    await _pump(tester, misses: 2);
    expect(find.textContaining('2 alarms had no ring recorded'), findsOneWidget);
  });

  testWidgets('singular wording for one miss', (tester) async {
    await _pump(tester, misses: 1);
    expect(find.textContaining('1 alarm had no ring recorded'), findsOneWidget);
    expect(find.textContaining('alarms'), findsNothing);
  });

  testWidgets('no misses → nothing, rest of home still renders', (tester) async {
    await _pump(tester, misses: 0);
    expect(find.textContaining('no ring recorded'), findsNothing);
    expect(find.text('Take pills'), findsWidgets); // hero/rows still there
  });

  testWidgets('paused → banner suppressed', (tester) async {
    await _pump(tester,
        misses: 2, pausedUntil: DateTime.now().add(const Duration(days: 2)));
    expect(find.textContaining('no ring recorded'), findsNothing);
  });
}
