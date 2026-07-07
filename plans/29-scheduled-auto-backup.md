---
status: in-progress
verified-by:
  - test/auto_backup_test.dart
---

# Plan 29 — Scheduled auto-backup (opportunistic, on app open)

**Outcome:** Takna keeps a silent local safety-net copy of the user's
reminders. On app open, if auto-backup is on and it has been more than 7 days
since the last one, the app writes the **same** backup JSON that Export
produces (`encodeBackup`, plan 03) into app-private documents storage
(`<docs>/backups/takna-auto-<yyyy-MM-dd>.json`), keeping the newest 5 files and
deleting older ones. Settings gains an Auto-backup On/Off toggle (default On)
and a muted "Last backup: <date>" line. There is **no** background job, no
WorkManager, no isolate — the write piggybacks on the launch code that already
runs `reconcile()`. Restore is unchanged: the file drops straight into the
existing manual Import flow (plan 03).

## Prereq

None new. Plan 03 (local backup/restore) is done — this reuses its
`encodeBackup` codec and `repo.getAll()` wholesale. No schema/DB change
(reminders already serialize). No new user-facing screen. One dependency,
`path_provider`, is added *as a direct dep* only — it is already resolved
transitively (via `drift_flutter` / `share_plus`; see `pubspec.lock`), so
`flutter pub add path_provider` pulls no new package, it just makes the direct
import honest.

**Why no background job (ladder rung 1 — does this need to exist at all?):** A
backup only has value when the data has changed, and reminder data only changes
while the user is *in the app*. A user who never opens Takna has nothing new to
lose. So "on app open, if stale" is not merely the lazy trigger — it is the
*correct* one: a WorkManager/`android_alarm_manager_plus` background isolate
would wake up to re-serialize bytes that are already backed up. CLAUDE.md line
23 records that `android_alarm_manager_plus` was deliberately not added and that
background Dart is avoided; this plan honors that.

## What already exists (traced)

- **The serialization to reuse verbatim.** `lib/core/database/backup.dart:9` —
  `String encodeBackup(List<Reminder> rows)`, pure, no I/O, the exact envelope
  Export writes. This plan calls it with no change; the written file is
  byte-identical to an Export file, so `decodeBackup` (`backup.dart:19`) and the
  existing Import path restore it with zero new code.
- **The one-shot row read.** `reminder_repository.dart:110` —
  `Future<List<Reminder>> getAll() => _db.watchAll().first`. Already used by
  Export (`settings_screen.dart:435-436`); reused here.
- **The launch hook — no new lifecycle plumbing.** `main.dart:33` already runs
  `container.read(schedulerProvider).reconcile();` on **every** launch,
  fire-and-forget (not awaited). `prefs` is already loaded at `main.dart:27` and
  `container` at `:28`. The auto-backup call slots in right after line 33 with
  the same objects in scope — no new provider, observer, or `AppLifecycleState`
  handler. (Settings' resume observer at `settings_screen.dart:42-49` is for
  permission re-probing and is unrelated.)
- **The Export write to mirror.** `settings_screen.dart:434-441` (`_export`)
  already does `encodeBackup(rows)` → `File(...).writeAsString(...)`. The only
  differences for auto-backup: the target directory is the **persistent** app
  documents dir (not `Directory.systemTemp`, which the OS may clear) and there
  is no share sheet — it is silent.
- **The prefs store + settings idiom.** Settings reads `_prefs` synchronously in
  `build` and toggles with `prefs.setBool(...) + setState` — the exact pattern
  of the "Speak title on ring" row (`settings_screen.dart:164-174`,
  `TkSegmented<bool>` On/Off). The new toggle copies it. `main.dart:27` already
  holds the same `SharedPreferences`.
- **The Data section to extend.** `settings_screen.dart:299-312` — the
  `TkSectionLabel('Data')` + `TkCard` holding Templates / Export / Import rows.
  Auto-backup lives next to it.

## Context (files this touches)

- `lib/core/database/auto_backup.dart` — **new**, the decide-write-prune seam:
  `Future<DateTime?> maybeAutoBackup({required Directory dir, required
  List<Reminder> rows, required DateTime now, required DateTime? lastBackup})`.
  Takes a `Directory` (not path_provider) and an explicit `now`/`lastBackup` so
  it unit-tests against a temp dir with no platform channels and no prefs. Calls
  `encodeBackup` (plan 03). Returns the timestamp to persist, or null if it
  skipped.
- `lib/main.dart` — wire it after the line-33 reconcile: gate on the
  `autoBackup` pref (default true), fetch rows via the repository, resolve
  `getApplicationDocumentsDirectory()`, read/write the `lastAutoBackup` prefs
  stamp, all inside a `try/catch` and fire-and-forget (`unawaited`) so a backup
  never blocks or breaks launch.
- `lib/features/settings/presentation/settings_screen.dart` — an Auto-backup
  card (On/Off `TkSegmented` + a muted "Last backup: <date>" / "never" line).
- `pubspec.yaml` — `path_provider` promoted to a direct dep (already transitive).
- `test/auto_backup_test.dart` — **new**.

No repository, scheduler, notification-service, DB-schema, or router change.

## Steps

1. **Dep.** `flutter pub add path_provider` (caret-pinned like the rest of the
   file). Already in `pubspec.lock` transitively, so nothing new downloads — this
   only authorizes the direct `import`.

2. **The pure-ish seam — `lib/core/database/auto_backup.dart`.**
   ```dart
   import 'dart:io';

   import 'package:intl/intl.dart';

   import 'backup.dart';
   import 'database.dart';

   const autoBackupInterval = Duration(days: 7);
   const keepBackups = 5;

   /// Writes a safety-net backup into <dir>/backups when [lastBackup] is null or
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
   ```
   // ponytail: hard-coded 7 days / keep 5 — constants, not settings. A user who
   // wants finer control has Export. Promote to prefs only if asked.

3. **Wire the launch hook — `main.dart`, right after line 33's reconcile.**
   ```dart
   // Opportunistic safety-net backup — never a background job (see
   // auto_backup.dart). Touches disk only on open, only when >7 days stale.
   if (prefs.getBool('autoBackup') ?? true) {
     unawaited(() async {
       try {
         final rows = await container.read(reminderRepositoryProvider).getAll();
         final dir = await getApplicationDocumentsDirectory();
         final lastMs = prefs.getInt('lastAutoBackup');
         final stamp = await maybeAutoBackup(
           dir: dir,
           rows: rows,
           now: DateTime.now(),
           lastBackup:
               lastMs == null ? null : DateTime.fromMillisecondsSinceEpoch(lastMs),
         );
         if (stamp != null) {
           await prefs.setInt('lastAutoBackup', stamp.millisecondsSinceEpoch);
         }
       } catch (_) {
         // A backup must NEVER break launch. Silent — next open retries.
       }
     }());
   }
   ```
   Add `import 'dart:async';` (for `unawaited`), `import 'package:path_provider/path_provider.dart';`,
   and `import 'core/database/auto_backup.dart';`. Default **On** (`?? true`):
   an app-private, permission-free, kilobyte-sized safety net that nobody
   discovered the toggle to enable is a safety net nobody has. Fire-and-forget
   mirrors the un-awaited `reconcile()` one line above — the first frame never
   waits on disk.
   // ponytail: reuse the already-loaded `prefs` and `container` from lines
   // 27-28; no new provider or lifecycle observer — the launch path already
   // runs on every open.

4. **Settings UI — `settings_screen.dart`, an Auto-backup card near the Data
   section (`:299-312`).** Add a `TkSectionLabel('Auto-backup')` + a `TkCard`
   using the same `Text` + `TkSegmented<bool>` idiom as "Speak title on ring"
   (`:164-174`):
   ```dart
   const TkSectionLabel('Auto-backup'),
   Padding(
     padding: const EdgeInsets.symmetric(horizontal: 20),
     child: TkCard(
       padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
       child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
         Text('Automatic backup', style: body(13.5, FontWeight.w600, t.ink)),
         const SizedBox(height: 6),
         Text(
           'Keeps a private copy of your reminders on this device. Restore it any time with Import.',
           style: body(12.5, FontWeight.w400, t.ink3, height: 1.5),
         ),
         const SizedBox(height: 10),
         TkSegmented<bool>(
           options: const [false, true],
           value: prefs.getBool('autoBackup') ?? true,
           labelOf: (v) => v ? 'On' : 'Off',
           onChanged: (v) async {
             await prefs.setBool('autoBackup', v);
             setState(() {});
           },
         ),
         const SizedBox(height: 12),
         Text(_lastBackupLabel(prefs), style: body(12, FontWeight.w500, t.ink3)),
       ]),
     ),
   ),
   ```
   With a tiny helper next to `_export`/`_import`:
   ```dart
   String _lastBackupLabel(SharedPreferences prefs) {
     final ms = prefs.getInt('lastAutoBackup');
     if (ms == null) return 'Last backup: never';
     final d = DateTime.fromMillisecondsSinceEpoch(ms);
     return 'Last backup: ${DateFormat('MMM d, y').format(d)}';
   }
   ```
   `DateFormat` and `SharedPreferences` are already imported in this file. No
   new widget. The label only refreshes on the next `build`, which is fine —
   the stamp is written on launch, before Settings is ever visited.
   // ponytail: display-only date line, no "back up now" button — the trigger is
   // automatic; a manual button is what Export already is.

## Done when

- `test/auto_backup_test.dart` (new) passes — pure, no platform channels, no
  prefs, using a real temp `Directory` (`Directory.systemTemp.createTempSync`)
  and fabricated `Reminder` rows (copy the row-builder from `backup_test.dart`):
  - **First run writes and round-trips:** `lastBackup: null`, 2 rows → returns a
    non-null timestamp; exactly one `takna-auto-<today>.json` exists under
    `<dir>/backups`; `decodeBackup(file.readAsString())` equals the 2 originals
    (proves it reuses plan 03's codec, not a divergent format).
  - **Too soon skips:** `lastBackup: now.subtract(const Duration(days: 1))` →
    returns null and writes **no** file.
  - **Stale writes:** `lastBackup: now.subtract(const Duration(days: 8))` →
    returns non-null and writes a file.
  - **Empty rows skip:** `rows: []`, `lastBackup: null` → returns null, no file
    (never overwrites with an empty backup).
  - **Prune keeps 5:** call `maybeAutoBackup` six times with `now` stepped one
    day forward each call (and `lastBackup` the previous `now`, so each runs) →
    exactly 5 `takna-auto-*.json` files remain; the earliest date is gone, the
    latest is present.
  - **Same-day overwrite:** two calls with the same calendar-day `now` (second
    with `lastBackup: null` to bypass the interval) → one file only, holding the
    second call's rows.
- `flutter analyze` clean.
- Existing suites still green — the change is additive; `main.dart`'s block is
  gated on the pref and fully `try`-caught, and `backup_test.dart` /
  `settings_resume_test.dart` are untouched.
- [ ] Manual (device/emulator): fresh install, add 2 reminders, cold-open the
  app → a `takna-auto-<date>.json` appears in the app's documents `/backups`
  (verify via `adb shell run-as <pkg> ls files/backups`, or delete a reminder
  and Import the file back — the reminder returns). Settings → Auto-backup shows
  "Last backup: <today>".
- [ ] Manual: toggle Auto-backup **Off**, cold-open again → no new file, stamp
  unchanged. Toggle back **On** → next open writes again. No crash either way.
- [ ] Manual: with a fresh backup already today, cold-open again same day →
  still one file for today (overwrite, not a second file); no growth.

## Out of scope

- **Any true background job** — WorkManager, `android_alarm_manager_plus`, a
  background isolate. Data changes only in-app, so on-open covers it; CLAUDE.md
  line 23 deliberately avoids background Dart.
- **Auto-restore / auto-sync / cloud** — this writes a silent local copy only;
  restoring stays the manual Import flow (plan 03). No accounts, no network
  (Android-only, offline).
- **Backing up to user-visible storage or the share sheet** — app-private
  documents dir; Export (plan 03) remains the share-out path.
- **Backing up settings/prefs** — reminders only, same `getAll()` +
  `encodeBackup` as Export; prefs take seconds to re-pick.
- **User-configurable interval or retention count** — hard-coded 7 days / keep
  5; a "back up now" button (that is Export).
- **Encryption of the backup file** — same plaintext JSON as Export; the file
  is in app-private storage.
- **iOS** — Android-only for now (per memory); `getApplicationDocumentsDirectory`
  works on both but this ships and is verified on Android.
