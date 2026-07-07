import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/core/notifications/vibrations.dart';

import 'package:drift/drift.dart' show Value;

void main() {
  group('catalog integrity', () {
    test('every entry has non-empty key and label', () {
      for (final v in vibeCatalog) {
        expect(v.key, isNotEmpty);
        expect(v.label, isNotEmpty);
      }
    });

    test('keys are unique', () {
      final keys = vibeCatalog.map((v) => v.key).toList();
      expect(keys.toSet().length, keys.length);
    });
  });

  group('vibeLabelFor', () {
    test('known key returns its catalog label', () {
      expect(vibeLabelFor('gentle'), vibeCatalog.first.label);
    });

    test('null and unknown key return Default (never throws)', () {
      expect(vibeLabelFor(null), 'Default');
      expect(vibeLabelFor('bogus'), 'Default');
    });
  });

  group('vibeKey column', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    RemindersCompanion base(String id, {Value<String?> vibeKey = const Value.absent()}) =>
        RemindersCompanion.insert(
          id: id,
          title: 't',
          startDateTime: DateTime.now(),
          timeZone: 'UTC',
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
          vibeKey: vibeKey,
        );

    test('absent vibeKey defaults to null', () async {
      await db.into(db.reminders).insert(base('a'));
      expect((await db.getById('a'))!.vibeKey, isNull);
    });

    test('round-trips a set vibeKey', () async {
      await db.into(db.reminders).insert(base('b', vibeKey: const Value('strong')));
      expect((await db.getById('b'))!.vibeKey, 'strong');
    });
  });
}
