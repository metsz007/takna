import 'dart:io';

import 'package:intl/intl.dart';

import 'backup.dart';
import 'database.dart';

const autoBackupInterval = Duration(days: 7);
const keepBackups = 5;

/// Writes a safety-net backup into `<dir>/backups` when [lastBackup] is null or
/// older than [autoBackupInterval]. Returns the timestamp to persist, or null
/// if it skipped (too soon, or nothing worth saving). Pure I/O against [dir]
/// — no path_provider, no prefs — so it unit-tests with a temp directory.
Future<DateTime?> maybeAutoBackup({
  required Directory dir,
  required List<Reminder> rows,
  required DateTime now,
  required DateTime? lastBackup,
}) async {
  if (lastBackup != null && now.difference(lastBackup) < autoBackupInterval) {
    return null; // too soon
  }
  // ponytail: skip empty — never overwrite a good backup with zero reminders,
  // and don't churn the disk for a user who has nothing to lose.
  if (rows.isEmpty) return null;

  final backups = Directory('${dir.path}/backups');
  await backups.create(recursive: true);
  // Date-only name = one file per day; a second open the same day overwrites
  // it (harmless dedupe). ISO names also sort chronologically for pruning.
  final stamp = DateFormat('yyyy-MM-dd').format(now);
  await File('${backups.path}/takna-auto-$stamp.json')
      .writeAsString(encodeBackup(rows)); // plan 03's codec, unchanged
  await _prune(backups);
  return now;
}

// Keep the newest [keepBackups] takna-auto-*.json; delete the rest. ISO date
// filenames sort lexically == chronologically, so take() from the front drops
// the oldest.
Future<void> _prune(Directory backups) async {
  final files = backups
      .listSync()
      .whereType<File>()
      .where((f) => f.uri.pathSegments.last.startsWith('takna-auto-'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  if (files.length <= keepBackups) return;
  for (final f in files.take(files.length - keepBackups)) {
    await f.delete();
  }
}

// ponytail: hard-coded 7 days / keep 5 — constants, not settings. A user who
// wants finer control has Export. Promote to prefs only if asked.
