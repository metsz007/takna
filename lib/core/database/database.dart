import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'database.g.dart';

class Reminders extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get notes => text().nullable()();
  // Optional sub-items, one per line (newline-delimited free text). Split for
  // display via checklistItems(); a memory aid shown on detail + ring, never
  // derived, scheduler ignores it (like `tag`). Null = no checklist.
  TextColumn get checklist => text().nullable()();
  DateTimeColumn get startDateTime => dateTime()();
  TextColumn get timeZone => text()();
  TextColumn get rruleString => text().nullable()();
  IntColumn get offsetMinutes => integer().withDefault(const Constant(0))();
  // 5 matches the UI default and the payload fallback in parsePayload().
  IntColumn get snoozeMinutes => integer().withDefault(const Constant(5))();
  BoolColumn get isEnabled => boolean().withDefault(const Constant(true))();
  BoolColumn get isAlarm => boolean().withDefault(const Constant(true))();
  DateTimeColumn get snoozedUntil => dateTime().nullable()();
  // JSON array of millisecondsSinceEpoch ints, one per skipped occurrence.
  // Null = no skips. User input (an explicit skip), not derived data.
  TextColumn get skippedDates => text().nullable()();
  // JSON array of [originalMillis, newMillis] pairs — user-relocated
  // occurrences (see recurrence.dart encodeMoves). Null = no moves. User input
  // (an explicit reschedule), not derived data.
  TextColumn get movedDates => text().nullable()();
  // Optional free-text tag for home filtering. Single tag per reminder; distinct
  // tags are derived in memory (never stored). Inert data — scheduler ignores it.
  TextColumn get tag => text().nullable()();
  // null = off; 'math' = solve a math problem before Dismiss will dismiss.
  // Text (not bool) so a future 'typed'/'shake' needs no new migration.
  // Ring-screen-only; scheduler/notification path ignores it.
  TextColumn get challenge => text().nullable()();
  // null = System default (unchanged channel/native behavior); a non-null key
  // names one lib/core/notifications/sounds.dart catalog entry. Never derived.
  TextColumn get soundKey => text().nullable()();
  // null = Default (standard repeating buzz); 'gentle'/'strong'/'none' name a
  // vibrations.dart catalog entry. Ring-screen-only — the scheduler and the
  // notification path ignore it (vibration rides native playAlarm, not the
  // channel). Never derived.
  TextColumn get vibeKey => text().nullable()();
  // 0 = off; N = after firing, re-ring every N minutes until dismissed. The
  // nag fire times are never stored — recomputed each reconcile.
  IntColumn get nagMinutes => integer().withDefault(const Constant(0))();
  // null = default 8 re-rings; N = re-ring at most N times (see picker: 2/4/8).
  // Read as (nagCount ?? 8).clamp(1, _maxNags). Nullable (unlike nagMinutes) so
  // existing Reminder(...) literals need no change. Ignored when nagMinutes==0.
  IntColumn get nagCount => integer().nullable()();
  // null = off; N = post a gentle (non-alarm) heads-up N minutes before the
  // real fire. Additive — the real alarm/notification still fires. Nullable
  // (unlike nagMinutes) so existing Reminder(...) literals need no change.
  IntColumn get headsUpMinutes => integer().nullable()();
  // Record of the user's Dismiss tap (like snoozedUntil): occurrences anchored
  // at or before this emit no fires. Self-expiring — never needs clearing.
  DateTimeColumn get dismissedUntil => dateTime().nullable()();
  // Chaining: when this reminder is dismissed, arm chainedReminderId to ring
  // chainDelayMinutes later (see setDismissedUntil). null id = no chain. Both
  // are user config, not derived — the chain *fire* is derived (a snoozedUntil),
  // this is the trigger rule the user set.
  TextColumn get chainedReminderId => text().nullable()();
  IntColumn get chainDelayMinutes => integer().nullable()();
  // true = a reusable shape, not a live reminder: hidden from home and never
  // scheduled (getEnabled() excludes it). Instantiated by copying via
  // /add?copy=. Non-nullable to match the other flag columns.
  BoolColumn get isTemplate => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Append-only audit log of alarm fires and terminal actions. Deliberately
/// outside the reconcile write-path: a fired row is a historical fact nothing
/// recomputes or schedules from. The title is a snapshot at fire time (not
/// derived data — the reminder may later be renamed or deleted).
class FiredEvents extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get reminderId => text()();
  TextColumn get title => text()();
  TextColumn get kind => text()(); // 'fired' | 'dismissed' | 'snoozed'
  DateTimeColumn get firedAt => dateTime()();
}

/// Single-row global app state that must be visible in every isolate. Lives in
/// the DB (not shared_preferences) because reconcile() also runs in the
/// notification background isolate, and the shared DB is the only cross-isolate
/// source of truth.
// ponytail: one-column single-row table, not a generic key/value store — one
// setting doesn't earn a KV schema. Widen to KV only when a second
// cross-isolate setting appears.
class AppState extends Table {
  IntColumn get id => integer().withDefault(const Constant(0))();
  DateTimeColumn get pausedUntil => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(tables: [Reminders, FiredEvents, AppState])
class AppDatabase extends _$AppDatabase {
  // shareAcrossIsolates: the notification background isolate (snooze from
  // the shade) writes to the same DB while the app may be running.
  AppDatabase()
      : super(driftDatabase(
            name: 'takna',
            native: const DriftNativeOptions(shareAcrossIsolates: true)));
  AppDatabase.forTesting(super.e);

  @override
  int get schemaVersion => 17;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onUpgrade: (m, from, to) async {
          if (from < 2) await m.addColumn(reminders, reminders.snoozedUntil);
          if (from < 3) await m.addColumn(reminders, reminders.isAlarm);
          if (from < 4) await m.createTable(firedEvents);
          if (from < 5) await m.addColumn(reminders, reminders.skippedDates);
          if (from < 6) await m.addColumn(reminders, reminders.tag);
          if (from < 7) await m.addColumn(reminders, reminders.challenge);
          if (from < 8) await m.createTable(appState);
          if (from < 9) await m.addColumn(reminders, reminders.soundKey);
          if (from < 10) {
            await m.addColumn(reminders, reminders.nagMinutes);
            await m.addColumn(reminders, reminders.dismissedUntil);
          }
          if (from < 11) await m.addColumn(reminders, reminders.movedDates);
          if (from < 12) await m.addColumn(reminders, reminders.headsUpMinutes);
          if (from < 13) await m.addColumn(reminders, reminders.isTemplate);
          if (from < 14) await m.addColumn(reminders, reminders.nagCount);
          if (from < 15) await m.addColumn(reminders, reminders.checklist);
          if (from < 16) await m.addColumn(reminders, reminders.vibeKey);
          if (from < 17) {
            await m.addColumn(reminders, reminders.chainedReminderId);
            await m.addColumn(reminders, reminders.chainDelayMinutes);
          }
          // ponytail: one text column, newline-delimited — not a child table
          // and not JSON. Ceiling: if an item ever needs its own fields (a
          // per-item due time, a stored done-flag), promote to a child table
          // then. Single-line strings don't earn that today.
        },
      );

  Stream<List<Reminder>> watchAll() => (select(reminders)
        ..orderBy([(t) => OrderingTerm.asc(t.startDateTime)]))
      .watch();

  Future<List<Reminder>> getEnabled() =>
      (select(reminders)..where((t) => t.isEnabled & t.isTemplate.not())).get();

  Future<Reminder?> getById(String id) =>
      (select(reminders)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> upsert(Reminder r) => into(reminders).insertOnConflictUpdate(r);

  Future<void> deleteById(String id) =>
      (delete(reminders)..where((t) => t.id.equals(id))).go();

  Future<void> setSnoozedUntil(String id, DateTime? until) =>
      (update(reminders)..where((t) => t.id.equals(id)))
          .write(RemindersCompanion(snoozedUntil: Value(until)));

  Future<void> setDismissedUntil(String id, DateTime? until) async {
    await (update(reminders)..where((t) => t.id.equals(id)))
        .write(RemindersCompanion(dismissedUntil: Value(until)));
    if (until == null) return; // a clear, not a dismiss — never arms
    final src = await getById(id);
    final targetId = src?.chainedReminderId;
    if (targetId == null || targetId == id) return; // no chain / self → no-op
    final target = await getById(targetId);
    if (target == null) return; // chained reminder was deleted → no-op
    final delay = (src!.chainDelayMinutes ?? 5).clamp(1, 720);
    await setSnoozedUntil(targetId, until.add(Duration(minutes: delay)));
    // ponytail: arming reuses setSnoozedUntil — the exact reboot-durable one-off
    // the scheduler already rebuilds (scheduler.dart:86). No new column, no new
    // scheduler branch. The caller reconciles right after (both dismiss paths
    // do), so the armed fire is scheduled in the same pass.
    // ponytail: no depth counter / cycle guard needed. Arming only *writes a
    // future snoozedUntil* — it never dismisses anything, so it cannot recurse.
    // A chain advances one hop per real human dismiss of a real ring; X→Y→X is a
    // user-driven ping-pong that stops the instant the user stops dismissing.
    // The targetId == id line kills the one trivial self-loop; that's the whole
    // guard.
  }

  Future<void> setEnabled(String id, bool enabled) =>
      (update(reminders)..where((t) => t.id.equals(id)))
          .write(RemindersCompanion(isEnabled: Value(enabled)));

  /// Records one alarm-history fact. [at] defaults to now; the param exists so
  /// the prune test can log an old row. Not reconcile-routed on purpose —
  /// append-only audit log.
  Future<void> logFired(String reminderId, String title, String kind,
      {DateTime? at}) async {
    await into(firedEvents).insert(FiredEventsCompanion.insert(
        reminderId: reminderId,
        title: title,
        kind: kind,
        firedAt: at ?? DateTime.now()));
    // ponytail: prune-on-insert, 90-day cap — no background job. Ceiling: if a
    // user fires hundreds/day, switch to keep-last-N.
    final cutoff = DateTime.now().subtract(const Duration(days: 90));
    await (delete(firedEvents)..where((t) => t.firedAt.isSmallerThanValue(cutoff)))
        .go();
  }

  Future<List<FiredEvent>> allEvents() => (select(firedEvents)
        ..orderBy([(t) => OrderingTerm.desc(t.firedAt)]))
      .get();

  Future<FiredEvent?> lastFired(String reminderId) => (select(firedEvents)
        ..where((t) => t.reminderId.equals(reminderId))
        ..orderBy([(t) => OrderingTerm.desc(t.firedAt)])
        ..limit(1))
      .getSingleOrNull();

  /// Global "pause all alarms until" timestamp, or null if not paused. A stale
  /// past value reads as not-paused (the scheduler treats it as inert).
  Future<DateTime?> getPausedUntil() async =>
      (await (select(appState)..where((t) => t.id.equals(0)))
              .getSingleOrNull())
          ?.pausedUntil;

  // id pinned to 0: an INTEGER PRIMARY KEY is a rowid alias, so an absent id
  // auto-increments (a new row per write) instead of using the column default.
  // Pinning keeps this a true single-row table that insertOnConflictUpdate
  // overwrites in place.
  Future<void> setPausedUntil(DateTime? until) => into(appState)
      .insertOnConflictUpdate(
          AppStateCompanion.insert(id: const Value(0), pausedUntil: Value(until)));
}
