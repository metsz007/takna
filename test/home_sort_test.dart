import 'package:flutter_test/flutter_test.dart';
import 'package:takna/core/database/database.dart';
import 'package:takna/features/reminders/presentation/providers.dart';
import 'package:takna/features/reminders/presentation/screens/home_screen.dart';

Reminder _r({
  required String id,
  String title = 't',
  DateTime? createdAt,
}) =>
    Reminder(
      id: id,
      title: title,
      notes: null,
      startDateTime: DateTime(2026, 7, 1, 9),
      timeZone: 'UTC',
      isTemplate: false,
      rruleString: null,
      offsetMinutes: 0,
      snoozeMinutes: 5,
      nagMinutes: 0,
      isEnabled: true,
      isAlarm: true,
      snoozedUntil: null,
      skippedDates: null,
      tag: null,
      createdAt: createdAt ?? DateTime(2026, 7, 1, 9),
      updatedAt: createdAt ?? DateTime(2026, 7, 1, 9),
    );

({DateTime at, bool snoozed}) _at(DateTime at) => (at: at, snoozed: false);

List<String> _ids(List<Reminder> rs) => rs.map((r) => r.id).toList();

void main() {
  group('sortedForHome (pure)', () {
    test('next fire: ascending by computed next-fire time', () {
      final a = _r(id: 'a');
      final b = _r(id: 'b');
      final c = _r(id: 'c');
      final nextAt = {
        'a': _at(DateTime(2026, 7, 1, 12)),
        'b': _at(DateTime(2026, 7, 1, 8)),
        'c': _at(DateTime(2026, 7, 1, 10)),
      };
      expect(_ids(sortedForHome([a, b, c], HomeSort.nextFire, nextAt)),
          ['b', 'c', 'a']);
    });

    test('next fire: no-upcoming (null nextAt) sinks to the bottom', () {
      final a = _r(id: 'a');
      final b = _r(id: 'b');
      final c = _r(id: 'c');
      final nextAt = <String, ({DateTime at, bool snoozed})?>{
        'a': _at(DateTime(2026, 7, 1, 12)),
        'b': null, // no upcoming fire
        'c': _at(DateTime(2026, 7, 1, 10)),
      };
      // b lands last regardless of its input position; the rest stay time-ordered.
      expect(_ids(sortedForHome([b, a, c], HomeSort.nextFire, nextAt)),
          ['c', 'a', 'b']);
    });

    test('alphabetical: case-insensitive A–Z by title', () {
      final banana = _r(id: 'a', title: 'Banana');
      final apple = _r(id: 'b', title: 'apple');
      final cherry = _r(id: 'c', title: 'Cherry');
      final sorted =
          sortedForHome([banana, apple, cherry], HomeSort.alphabetical, {});
      expect(sorted.map((r) => r.title).toList(),
          ['apple', 'Banana', 'Cherry']);
    });

    test('recently added: newest createdAt first', () {
      final old = _r(id: 'a', createdAt: DateTime(2026, 7, 1));
      final mid = _r(id: 'b', createdAt: DateTime(2026, 7, 5));
      final recent = _r(id: 'c', createdAt: DateTime(2026, 7, 8));
      expect(_ids(sortedForHome([old, mid, recent], HomeSort.recentlyAdded, {})),
          ['c', 'b', 'a']);
    });

    test('deterministic tiebreak: equal keys sort by ascending id, stable on repeat', () {
      // Equal titles → falls back to id order.
      final x = _r(id: 'x', title: 'same');
      final m = _r(id: 'm', title: 'same');
      final a = _r(id: 'a', title: 'same');
      final once = _ids(sortedForHome([x, m, a], HomeSort.alphabetical, {}));
      expect(once, ['a', 'm', 'x']);
      // Same input sorts to the same output on repeat (guards List.sort instability).
      final twice = _ids(sortedForHome([x, m, a], HomeSort.alphabetical, {}));
      expect(twice, once);

      // Equal fire times → also id order.
      final t = DateTime(2026, 7, 1, 9);
      final nextAt = {'x': _at(t), 'm': _at(t), 'a': _at(t)};
      expect(_ids(sortedForHome([x, m, a], HomeSort.nextFire, nextAt)),
          ['a', 'm', 'x']);
    });
  });
}
