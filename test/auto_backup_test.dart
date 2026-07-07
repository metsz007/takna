import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:takna/core/database/auto_backup.dart';
import 'package:takna/core/database/backup.dart';
import 'package:takna/core/database/database.dart';

Reminder _r(String id) {
  final t = DateTime(2026, 1, 1, 9);
  return Reminder(
    id: id,
    title: 'Reminder $id',
    notes: null,
    startDateTime: t,
    timeZone: 'UTC',
    isTemplate: false,
    rruleString: null,
    offsetMinutes: 0,
    snoozeMinutes: 10,
    nagMinutes: 0,
    isEnabled: true,
    isAlarm: true,
    snoozedUntil: null,
    createdAt: t,
    updatedAt: t,
  );
}

List<File> _backupFiles(Directory dir) => Directory('${dir.path}/backups')
    .listSync()
    .whereType<File>()
    .where((f) => f.uri.pathSegments.last.startsWith('takna-auto-'))
    .toList()
  ..sort((a, b) => a.path.compareTo(b.path));

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('takna_auto_backup'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('first run writes and round-trips through decodeBackup', () async {
    final rows = [_r('a'), _r('b')];
    final now = DateTime(2026, 3, 10, 8);

    final stamp = await maybeAutoBackup(
        dir: dir, rows: rows, now: now, lastBackup: null);

    expect(stamp, isNotNull);
    final files = _backupFiles(dir);
    expect(files.length, 1);
    expect(files.single.uri.pathSegments.last, 'takna-auto-2026-03-10.json');
    expect(decodeBackup(files.single.readAsStringSync()), rows);
  });

  test('too soon skips and writes no file', () async {
    final now = DateTime(2026, 3, 10, 8);
    final stamp = await maybeAutoBackup(
      dir: dir,
      rows: [_r('a')],
      now: now,
      lastBackup: now.subtract(const Duration(days: 1)),
    );

    expect(stamp, isNull);
    expect(Directory('${dir.path}/backups').existsSync(), isFalse);
  });

  test('stale (8 days) writes', () async {
    final now = DateTime(2026, 3, 10, 8);
    final stamp = await maybeAutoBackup(
      dir: dir,
      rows: [_r('a')],
      now: now,
      lastBackup: now.subtract(const Duration(days: 8)),
    );

    expect(stamp, isNotNull);
    expect(_backupFiles(dir).length, 1);
  });

  test('empty rows skip — never overwrite with an empty backup', () async {
    final stamp = await maybeAutoBackup(
        dir: dir, rows: [], now: DateTime(2026, 3, 10, 8), lastBackup: null);

    expect(stamp, isNull);
    expect(Directory('${dir.path}/backups').existsSync(), isFalse);
  });

  test('prune keeps the newest 5', () async {
    // Step > the 7-day interval each call so each one actually writes (and the
    // interval gate is genuinely exercised), giving 6 distinct date files.
    var now = DateTime(2026, 3, 1, 8);
    DateTime? last;
    for (var i = 0; i < 6; i++) {
      final stamp = await maybeAutoBackup(
          dir: dir, rows: [_r('a')], now: now, lastBackup: last);
      expect(stamp, isNotNull); // each call wrote
      last = now;
      now = now.add(const Duration(days: 8));
    }

    final files = _backupFiles(dir);
    expect(files.length, keepBackups);
    final names = files.map((f) => f.uri.pathSegments.last).toList();
    expect(names, isNot(contains('takna-auto-2026-03-01.json'))); // oldest gone
    expect(names, contains('takna-auto-2026-04-10.json')); // newest present
  });

  test('same-day second run overwrites (one file, latest rows)', () async {
    final now = DateTime(2026, 3, 10, 8);
    await maybeAutoBackup(
        dir: dir, rows: [_r('a')], now: now, lastBackup: null);
    // Bypass the interval with lastBackup null so the second write runs.
    await maybeAutoBackup(
        dir: dir, rows: [_r('b'), _r('c')], now: now, lastBackup: null);

    final files = _backupFiles(dir);
    expect(files.length, 1);
    final stamp = DateFormat('yyyy-MM-dd').format(now);
    expect(files.single.uri.pathSegments.last, 'takna-auto-$stamp.json');
    expect(decodeBackup(files.single.readAsStringSync()), [_r('b'), _r('c')]);
  });
}
