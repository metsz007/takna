---
status: in-progress
verified-by:
  - test/home_search_test.dart
---

# Plan 28 — Home search (title + notes)

**Outcome:** The home screen gains a text search field that filters the list to
reminders whose **title or notes** contain the typed text (case-insensitive
substring). It composes with the tag chips from plan 08 — selecting a tag *and*
typing a query narrows to the intersection. It is pure in-memory filtering of
the already-watched list, exactly like `distinctTags` and the tag filter: no DB
query, no FTS, no new column, no scheduler touch. Empty query = show everything
(search inactive). Transient, like the tag filter — reopening the app shows an
empty box and the full list.

## Prereq

None new. Plan 08 (tags + `tagFilterProvider` + `distinctTags` + `_TagChips`,
done) is the sibling this slots beside; plan 17 (`_QuickTimers`, done) is the
`ConsumerWidget`-with-inline-chip pattern the search field mirrors. `notes` has
existed since v1 (already searched-adjacent — it shows on detail, the ring
screen, and the notification body). No schema/DB change, no new dependency, no
`providers.dart` change (the query is UI-transient state, declared in
`home_screen.dart` next to `tagFilterProvider`, not a data provider).

## What already exists (traced)

- **The tag filter is the exact shape to copy.** `home_screen.dart:23` declares
  the transient filter as a top-level `StateProvider`:
  ```dart
  final tagFilterProvider = StateProvider<String?>((ref) => null);
  ```
  Search adds a sibling `searchQueryProvider = StateProvider<String>((ref) => '')`
  right beside it — same file, same "transient UI state, not persisted"
  convention (plan 08 Design decisions).
- **The one filter site to extend.** `home_screen.dart:174-179` in
  `_HomeList.build` computes the tag-filtered list once, and everything
  downstream (hero, today/upcoming split) reads `visible`:
  ```dart
  final reminders = [for (final r in allReminders) if (!r.isTemplate) r];
  final tags = distinctTags(reminders);
  final raw = ref.watch(tagFilterProvider);
  final sel = tags.contains(raw) ? raw : null; // clamp stale selection → All
  final visible = sel == null
      ? reminders
      : [for (final r in reminders) if (r.tag == sel) r];
  ```
  This plan folds the query into that single `visible` comprehension (step 3) so
  the hero loop (`:182-188`) and the today/upcoming split (`:189-194`) filter for
  free — no downstream edits.
- **`notes` is a nullable column on the same row.** The `Reminder` drift row
  carries `notes` (nullable text); `tags_test.dart:9` already constructs rows
  with a `notes:` field. The match helper must null-guard it (`r.notes?...`).
- **The pure-helper test seam.** `distinctTags` (`home_screen.dart:19-20`) is a
  top-level pure function unit-tested directly in `test/tags_test.dart` (no
  widget pump). The new `matchesQuery` helper follows that exact seam — one pure
  function, one pure test file.
- **The inline-chip / local-styling idiom.** `_TagChips` (`:240-273`) and
  `_QuickTimers` (`:279-326`) are `ConsumerWidget`s that style their controls
  locally against theme tokens (`t.field`, `t.line`, `t.ink2`, `t.accent`) —
  no shared widget. The search field matches: a locally-styled rounded field, no
  new `TkSearchField` abstraction.
- **The ListView render order.** `home_screen.dart:213-233` stacks
  `_Header` → `_QuickTimers` → `_PauseBanner` → `if (tags.isNotEmpty) _TagChips`
  → reliability banner → hero → sections. The search field slots in just before
  the tag chips (the two form the "narrow the list" cluster), and a "no matches"
  hint slots in after the sections.

## Context (files this touches)

- `lib/features/reminders/presentation/screens/home_screen.dart` — add
  `searchQueryProvider`, a top-level pure `matchesQuery(...)` helper, a
  `_SearchField` `ConsumerStatefulWidget`, one changed line in the `visible`
  comprehension, and two conditional entries in the `_HomeList` ListView (the
  field + a "no matches" hint).
- `test/home_search_test.dart` — **new**; pure unit tests for `matchesQuery`,
  alongside `test/tags_test.dart`.

No `providers.dart`, repository, scheduler, notification, DB, or router change —
search is inert in-memory filtering, the same class of change as plan 08's tag
filter.

## Steps

1. **Query provider (`home_screen.dart`, next to `tagFilterProvider` at :23).**
   ```dart
   /// Transient home search text ('' = inactive). Not persisted — same as
   /// tagFilterProvider; reopening shows an empty box.
   final searchQueryProvider = StateProvider<String>((ref) => '');
   ```

2. **Pure match helper (top-level, beside `distinctTags` at :19).**
   ```dart
   /// Case-insensitive substring match over a reminder's title and notes.
   /// A blank query matches everything (search inactive). Pure/top-level so it's
   /// unit-testable without a widget, same seam as distinctTags.
   bool matchesQuery(Reminder r, String query) {
     final q = query.trim().toLowerCase();
     if (q.isEmpty) return true;
     return r.title.toLowerCase().contains(q) ||
         (r.notes?.toLowerCase().contains(q) ?? false);
   }
   ```
   // ponytail: plain `contains` over two fields is the whole feature — no FTS,
   // no drift query, no tokenizer, no fuzzy/typo matching. Upgrade path: if the
   // list ever gets big enough that in-memory scan lags (thousands of rows,
   // which this local app will never hit), move to a drift `LIKE` query.

3. **Fold the query into the single filter site (`:177-179`).** Replace the
   `visible` definition with one comprehension that applies both the tag filter
   and the search — downstream (hero, today/upcoming) keeps reading `visible`:
   ```dart
   final query = ref.watch(searchQueryProvider);
   final visible = [
     for (final r in reminders)
       if ((sel == null || r.tag == sel) && matchesQuery(r, query)) r
   ];
   ```
   // ponytail: composing tag + search is just `&&` in the existing comprehension
   // — AND of two predicates, order-independent. No separate second pass.

4. **Search field widget (`home_screen.dart`).** A `ConsumerStatefulWidget`
   holding a `TextEditingController` (needed for the clear button) that pushes
   every keystroke into the provider and clears both on the "x":
   ```dart
   /// Inline home search box: filters title+notes as you type. Locally styled
   /// like _TagChips — no shared widget (one caller). Controller lets the clear
   /// button reset both the field and the provider.
   class _SearchField extends ConsumerStatefulWidget {
     const _SearchField();
     @override
     ConsumerState<_SearchField> createState() => _SearchFieldState();
   }

   class _SearchFieldState extends ConsumerState<_SearchField> {
     final _c = TextEditingController();
     @override
     void dispose() { _c.dispose(); super.dispose(); }
     @override
     Widget build(BuildContext context) {
       final t = context.tk;
       final has = _c.text.isNotEmpty;
       return Padding(
         padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
         child: Container(
           padding: const EdgeInsets.symmetric(horizontal: 12),
           decoration: BoxDecoration(
             color: t.field,
             borderRadius: BorderRadius.circular(20),
             border: Border.all(color: t.line),
           ),
           child: Row(children: [
             Icon(Icons.search, size: 18, color: t.ink3),
             const SizedBox(width: 8),
             Expanded(
               child: TextField(
                 controller: _c,
                 onChanged: (v) {
                   ref.read(searchQueryProvider.notifier).state = v;
                   setState(() {}); // toggle the clear button
                 },
                 style: body(14, FontWeight.w500, t.ink),
                 cursorColor: t.accent,
                 decoration: InputDecoration(
                   isDense: true,
                   border: InputBorder.none,
                   hintText: 'Search reminders',
                   hintStyle: body(14, FontWeight.w500, t.ink3),
                 ),
               ),
             ),
             if (has)
               GestureDetector(
                 behavior: HitTestBehavior.opaque,
                 onTap: () {
                   _c.clear();
                   ref.read(searchQueryProvider.notifier).state = '';
                   setState(() {});
                 },
                 child: Icon(Icons.close, size: 18, color: t.ink3),
               ),
           ]),
         ),
       );
     }
   }
   ```
   // ponytail: ConsumerStatefulWidget (not the stateless ConsumerWidget the
   // chips use) only because the clear button needs a controller to reset the
   // field text. The clear "x" is a standard, expected search affordance — not
   // over-build.

5. **Render the field + a "no matches" hint in the ListView (`:213-233`).** Add a
   `showSearch` gate mirroring the existing `if (tags.isNotEmpty)` conditional-
   affordance pattern, so a tiny home stays clean but search never vanishes
   mid-query:
   ```dart
   final showSearch = reminders.length >= _searchMin || query.trim().isNotEmpty;
   ```
   with a top-level `const _searchMin = 6;` (near `_durations` at :52). Then in
   the `children:` list, before the tag chips:
   ```dart
   if (showSearch) const _SearchField(),
   if (tags.isNotEmpty) _TagChips(tags: tags, selected: sel),
   ```
   and after the two `section(...)` entries, a blank-result hint:
   ```dart
   if (visible.isEmpty && query.trim().isNotEmpty)
     Padding(
       padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
       child: Center(
         child: Text('No reminders match "${query.trim()}"',
             textAlign: TextAlign.center,
             style: body(13.5, FontWeight.w500, t.ink2)),
       ),
     ),
   ```
   // ponytail: `_searchMin = 6` mirrors `if (tags.isNotEmpty)` — an affordance
   // that only appears once it earns its space. `|| query.isNotEmpty` keeps the
   // field on screen if a delete drops the count under the gate mid-search.
   // The empty-result hint prevents a blank screen (a tag filter can't hit this
   // — stale tags clamp to All — so it's the search's own empty case).

## Done when

- `test/home_search_test.dart` (new) passes. It reuses `tags_test.dart`'s pure
  `_r(...)` row builder (extended with a `notes:` param) and unit-tests
  `matchesQuery` directly — no widget pump, matching the `distinctTags` tests:
  - **Title match, case-insensitive:** `matchesQuery(_r(title: 'Take Pills'), 'pill')`
    is `true`; `'PILL'` is also `true`.
  - **Notes match:** `_r(title: 'Meds', notes: 'Two tablets')` with query
    `'tablet'` is `true`.
  - **Null notes never throws:** `_r(title: 'Meds', notes: null)` with query
    `'anything'` is `false` (title miss, notes null-guarded — no crash).
  - **No match:** `_r(title: 'Meds', notes: 'pills')` with query `'gym'` is
    `false`.
  - **Blank query matches everything:** `''` and `'   '` each return `true`
    regardless of the row (search inactive).
  - **Trim + case are normalized:** `'  Pill '` matches `_r(title: 'take pills')`.
- `flutter analyze` clean.
- Existing suites still green — `test/tags_test.dart` unchanged (tag filter is
  untouched; the `visible` comprehension still narrows by `sel` identically when
  the query is blank).
- [ ] Manual (device/emulator): with 6+ reminders, a search box shows above the
  tag chips. Type part of a title → the list (and hero) narrows to matches as you
  type; clear via the "x" → full list returns. Type text that only appears in a
  reminder's **notes** → that reminder shows. Select a tag **and** type a query →
  only reminders with that tag *and* matching text remain. Type gibberish →
  "No reminders match …" hint, no blank screen.
- [ ] Manual: with fewer than 6 reminders the search box is hidden (uncluttered);
  it does not affect the hero or sections.

## Out of scope

- **FTS / any DB query change** — pure in-memory `contains` over the watched
  list; no drift `LIKE`, no index, no new column.
- **Searching fields other than title + notes** — not tag, recurrence label,
  time, or sound. (Tag is already filterable via the chips.)
- **Fuzzy / typo-tolerant / ranked matching** — plain substring only.
- **Persisting the query across launches** — transient, like `tagFilterProvider`.
- **A search icon that expands/collapses an app-bar field, voice search, or
  search history** — an always-inline field (gated by count) is the whole affordance.
- **Highlighting the matched substring in rows** — filter only, no per-row markup.
- **Any scheduler/notification/repository change** — search never reaches the DB
  or the alarm queue.
