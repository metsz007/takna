---
status: in-progress
verified-by:
  - test/home_sort_test.dart
---

# Plan 26 — Home screen sort options

**Outcome:** The home reminder list can be ordered three ways — **next fire
time** (default, today's behavior), **alphabetical** (A–Z by title), and
**recently added** (newest first) — chosen from one `TkSegmented` row in
Settings and persisted as a single `SharedPreferences` string. The choice
applies as one comparator over the reminders inside the Today / Upcoming
sections. Unset → next-fire, so a fresh install or anyone who never touches the
setting sees exactly today's list. No DB/schema change, no new dependency, no
scheduler/notification change.

## Prereq

None new. Plan 08 (tags/filtering, which added `visible` + the section split),
plan 17 (quick timers) are done. This is a UI + prefs change across
`home_screen.dart`, `providers.dart`, `settings_screen.dart`, and `main.dart`,
mirroring the existing `ThemeModeNotifier` prefs pattern one-for-one.

## What already exists (traced)

- **The prefs-as-synchronous-state pattern to clone.** `providers.dart:76-94` —
  `ThemeModeNotifier extends Notifier<ThemeMode>`: `build()` returns a default,
  `set(m)` updates `state` then `prefs.setString('themeMode', m.name)`,
  `load(prefs)` reads the saved name back on startup. Exposed as
  `themeModeProvider` (a `NotifierProvider`). `load(prefs)` is called once in
  `main.dart:29` (`container.read(themeModeProvider.notifier).load(prefs)`), and
  `ref.watch(themeModeProvider)` reads it synchronously in `build`. The home
  sort needs exactly this shape — an enum, a default, a persisted name, read
  synchronously during the home list build. **Clone it; do not invent a new
  prefs mechanism.** (The snooze-preset plan 22 read raw `prefs.getInt` in a
  `StatefulWidget` because it lived on the ring screen, which has no provider
  scope for prefs; the home list is provider-scoped, so the `themeMode` Notifier
  pattern is the right one — cleaner than a raw prefs read.)
- **The Settings row to clone.** `settings_screen.dart:286-295` — the "Theme"
  `TkSegmented<ThemeMode>` with three options, `value: themeMode`,
  `labelOf:` a `switch`, `onChanged: (m) => ref.read(themeModeProvider.notifier).set(m)`.
  A sort row is a verbatim copy with a `HomeSort` enum. `TkSegmented` lives at
  `lib/core/theme/widgets.dart:6`; three options fit the segmented control
  (Theme already renders Light/Dark/Auto).
- **Where the ordering happens today (and what it actually is).** In
  `_HomeList.build` (`home_screen.dart:176-194`): `visible` is the filtered
  list, then a loop (182-188) fills `nextAt` (`effectiveNextFire` per reminder)
  and picks the `hero`, then the split loop (191-194) appends each reminder to
  `today` or `upcoming` **in `visible`'s order**. `visible` inherits
  `watchAll()`'s order, which is `orderBy startDateTime asc`
  (`database.dart:124`). So today's rows are ordered by `startDateTime`, not by
  computed next fire — identical for one-shot reminders (`startDateTime` *is* the
  fire time, the common case) but stale for recurring rows (whose anchor is
  often in the past). The "next fire time" option below sorts by the already-
  computed `nextAt[r.id].at` — matching perceived current behavior for one-shots
  and *correcting* recurring rows. // ponytail: this is a deliberate, honest
  improvement over the literal DB order, not a behavior-preservation trap; the
  option is named "next fire time" and that's what it does.
- **`effectiveNextFire`** (`recurrence.dart:142`) returns
  `({DateTime at, bool snoozed})?` — null when a reminder has no upcoming fire
  (disabled, or a past one-shot). Already computed into the `nextAt` map; the
  comparator reuses that map, no recompute.
- **The pure-top-level-function test idiom.** `distinctTags`
  (`home_screen.dart:19-20`) and `quickTimerReminder` (30-48) are top-level pure
  functions in this file, tested directly (no widget pump) in `tags_test.dart`
  and `quick_timer_test.dart`. The sort comparator follows the same idiom — a
  top-level `sortedForHome(...)` tested without pumping a widget.

## Context (files this touches)

- `lib/features/reminders/presentation/providers.dart` — add a `HomeSort` enum,
  a `HomeSortNotifier` (clone of `ThemeModeNotifier`), and `homeSortProvider`.
- `lib/main.dart` — one line: `container.read(homeSortProvider.notifier).load(prefs)`
  next to the existing `themeMode` load at line 29.
- `lib/features/reminders/presentation/screens/home_screen.dart` — a top-level
  `sortedForHome(...)`; in `_HomeList.build`, watch `homeSortProvider` and feed
  the sorted list into the Today/Upcoming split.
- `lib/features/settings/presentation/settings_screen.dart` — one
  `TkSegmented<HomeSort>` row (cloned from the Theme row) in the Appearance card.
- `test/home_sort_test.dart` — **new**; direct tests of `sortedForHome`.

No repository, scheduler, DB, notification-service, router, or `add_edit` change.

## Steps

1. **Enum + Notifier + provider (`providers.dart`).** Directly below
   `ThemeModeNotifier` / `themeModeProvider` (lines 76-94), add:
   ```dart
   enum HomeSort { nextFire, alphabetical, recentlyAdded }

   class HomeSortNotifier extends Notifier<HomeSort> {
     @override
     HomeSort build() => HomeSort.nextFire;

     Future<void> set(HomeSort s) async {
       state = s;
       final prefs = await SharedPreferences.getInstance();
       await prefs.setString('homeSort', s.name);
     }

     void load(SharedPreferences prefs) {
       final saved = prefs.getString('homeSort');
       if (saved != null) {
         state = HomeSort.values
             .firstWhere((s) => s.name == saved, orElse: () => HomeSort.nextFire);
       }
     }
   }

   final homeSortProvider =
       NotifierProvider<HomeSortNotifier, HomeSort>(HomeSortNotifier.new);
   ```
   // ponytail: byte-for-byte the `themeMode` shape — same default/set/load/name
   // pattern, same `SharedPreferences` import already in this file. No new
   // dependency, no migration (absent key → `nextFire` everywhere).

2. **Load on startup (`main.dart`).** After line 29
   (`container.read(themeModeProvider.notifier).load(prefs);`) add:
   ```dart
   container.read(homeSortProvider.notifier).load(prefs);
   ```

3. **Comparator (`home_screen.dart`).** Add a top-level pure function next to
   `distinctTags` (after line 20):
   ```dart
   /// Orders the home list per the chosen [HomeSort]. Reuses the caller's
   /// already-computed [nextAt] map (no re-expansion). Pure/top-level so it's
   /// testable without a widget, like `distinctTags`.
   List<Reminder> sortedForHome(List<Reminder> rs, HomeSort sort,
       Map<String, ({DateTime at, bool snoozed})?> nextAt) {
     int cmp(Reminder a, Reminder b) {
       final p = switch (sort) {
         HomeSort.alphabetical =>
           a.title.toLowerCase().compareTo(b.title.toLowerCase()),
         HomeSort.recentlyAdded => b.createdAt.compareTo(a.createdAt), // newest first
         HomeSort.nextFire => () {
           final at = nextAt[a.id]?.at, bt = nextAt[b.id]?.at;
           if (at == null && bt == null) return 0;
           if (at == null) return 1;  // no-upcoming sinks to the bottom
           if (bt == null) return -1;
           return at.compareTo(bt);
         }(),
       };
       return p != 0 ? p : a.id.compareTo(b.id); // deterministic tiebreak
     }
     return [...rs]..sort(cmp);
   }
   ```
   // ponytail: `List.sort` isn't stable, so equal titles / equal fire times /
   // same-ms `createdAt` (imports) would jitter between rebuilds — the id
   // tiebreak makes every ordering deterministic for one extra `compareTo`. No
   // separate stable-sort import.

4. **Wire it into the build (`home_screen.dart`).** In `_HomeList.build`, after
   the `nextAt`/`hero` loop finishes (line 188) and before the Today/Upcoming
   split (189-194):
   ```dart
   final sorted = sortedForHome(visible, ref.watch(homeSortProvider), nextAt);
   ```
   Then change the split loop (191) from `for (final r in visible)` to
   `for (final r in sorted)`. The hero loop (182-188) stays over `visible` — it
   picks the earliest fire regardless of sort, so its input order is irrelevant.
   // ponytail: sort only reorders rows *within* the Today/Upcoming grouping;
   the grouping (by next-fire day) and the hero pick are unchanged. One
   comparator, one insertion point.

5. **Settings row (`settings_screen.dart`).** In the Appearance `TkCard`
   (`278-298`), after the Theme `TkSegmented` block (before the card closes),
   add a divider + a sort row cloned from the Theme row:
   ```dart
   Container(height: 1, color: t.line,
       margin: const EdgeInsets.symmetric(vertical: 16)),
   Text('Sort reminders by', style: body(13.5, FontWeight.w600, t.ink)),
   const SizedBox(height: 10),
   TkSegmented<HomeSort>(
     options: const [HomeSort.nextFire, HomeSort.alphabetical, HomeSort.recentlyAdded],
     value: ref.watch(homeSortProvider),
     labelOf: (s) => switch (s) {
       HomeSort.nextFire => 'Time',
       HomeSort.alphabetical => 'A–Z',
       HomeSort.recentlyAdded => 'Recent',
     },
     onChanged: (s) => ref.read(homeSortProvider.notifier).set(s),
   ),
   ```
   // ponytail: lives in the existing Appearance card (sort order is a display
   // preference, like theme) — reuses the card + a divider instead of a new
   // TkSectionLabel/TkCard. Short labels (`Time`/`A–Z`/`Recent`) so three
   // options fit the segmented control, same as Light/Dark/Auto.

## Done when

- `test/home_sort_test.dart` (new) passes. It builds fabricated `Reminder`s (copy
  the `_r(...)` helper from `tags_test.dart:6-24`, which already sets every
  required field) plus a hand-built
  `Map<String, ({DateTime at, bool snoozed})?> nextAt`, and calls `sortedForHome`
  directly (no widget pump), matching the `distinctTags` test idiom. Cases:
  - **next fire:** three reminders with `nextAt` times out of input order →
    result is ascending by `.at`.
  - **next fire, no-upcoming sinks:** one reminder with `nextAt[id] == null` →
    it lands last regardless of input position; the rest stay time-ordered.
  - **alphabetical:** titles `'Banana' / 'apple' / 'Cherry'` → `['apple',
    'Banana', 'Cherry']` (case-insensitive).
  - **recently added:** distinct `createdAt` → newest first.
  - **deterministic tiebreak:** two reminders with equal titles (or equal fire
    times) return in ascending-`id` order, and the same input sorts to the same
    output on repeat (guards `List.sort` instability).
- `flutter analyze` clean.
- Existing home/tag suites still green — `tags_test.dart`, `quick_timer_test.dart`,
  `hero_copy_test.dart` (the hero pick and section grouping are untouched;
  `sortedForHome` only reorders rows within sections).
- [ ] Manual (device/emulator): Settings → Appearance → "Sort reminders by" →
  switch to **A–Z** → the Today/Upcoming rows reorder alphabetically; the hero
  card is unchanged. Switch to **Recent** → newly added reminders (add one) jump
  to the top of their section. Switch back to **Time** → rows order by soonest
  fire. Force-quit and reopen → the last-chosen sort is still applied.
- [ ] Manual: with a recurring reminder whose anchor date is in the past, **Time**
  sort places it by its *next* occurrence (not buried by its old
  `startDateTime`), confirming the next-fire comparator vs the old DB order.

## Out of scope

- **Per-section or per-tag sort**, ascending/descending toggle, or a secondary
  sort key — one global comparator, three fixed options, fixed directions
  (next-fire asc, A–Z, newest-first).
- **Changing the hero pick or the Today/Upcoming grouping** — sort reorders rows
  *within* sections only; earliest-fire still wins the hero, day-of-next-fire
  still splits the sections.
- **Sorting templates or the ring/detail/widget surfaces** — this is the home
  list only; templates stay hidden (`home_screen.dart:173`).
- **A manual drag-to-reorder / custom order** — that needs a stored order column
  (derived-data / schema change); out of scope, ask if wanted.
- Any DB/schema change, new dependency, or scheduler/reliability change.
