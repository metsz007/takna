---
status: in-progress
verified-by:
  - test/tag_suggestions_test.dart
---

# Plan 23 — Tag suggestion chips in add/edit

**Outcome:** The add/edit reminder screen shows the user's existing distinct
tags as tappable pill chips under the free-text tag field; tapping a chip fills
the field with that tag. The row is hidden when no tags exist yet. Nothing about
how tags are stored changes — no normalization, no case-merging, chips only.

## Prereq

Plan 08 (Tags + home filtering, done) — it added the `tag` column, the
`_tag` field in add/edit, and the top-level `distinctTags(List<Reminder>)`
helper this plan reuses. No DB/schema change, no new dependency, no
scheduler/notification/repository change.

## What already exists (traced)

- **The distinct-tag source (single, reused).** `home_screen.dart:19`
  `List<String> distinctTags(List<Reminder> rs)` — dedupes, drops null, sorts.
  It is the *only* place the home filter chips derive their tag set: in
  `_HomeList.build` (home_screen.dart:173-174) the list is first stripped of
  templates (`[for (final r in allReminders) if (!r.isTemplate) r]`) and then
  passed to `distinctTags`. This function is already public and already reused
  by `test/tags_test.dart`. This plan imports and calls it — it does **not**
  compute distinct tags a second way.
- **The reminder list provider.** `providers.dart:22`
  `remindersStreamProvider` (`StreamProvider<List<Reminder>>` → `watchAll()`).
  Reading it is the established UI-read path (CLAUDE.md one-directional flow: UI
  reads state via providers). `add_edit_reminder_screen.dart` is a
  `ConsumerStatefulWidget`, so `ref.watch` is available in `build`.
- **The tag field.** `add_edit_reminder_screen.dart:638-657` — a `TkCard`
  holding `Icon(Icons.label_outline)` + a borderless `TextField(controller: _tag)`.
  This is where the chips go.
- **The chip look to copy.** `home_screen.dart:248-260` (`_TagChips.chip`) — the
  pill style (`t.field`/`t.line`, radius 20, `body(13, w600, t.ink2)`). The
  audit flagged this inline pill duplicated at home_screen.dart:238/278, but per
  scope this plan does **not** do a shared-`TkChip` refactor — it copies the few
  lines of pill styling locally, the same call the codebase already makes twice.
- **The `ponytail:` debt to retire.** `add_edit_reminder_screen.dart:197-199`
  (inside `_save`): "no autocomplete against existing tags … Add suggestions
  only if typos become a real complaint." Suggestions now exist — update this
  comment (the length-cap note stays true).

## Context (files this touches)

- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  import `distinctTags` from home_screen; in `build`, watch
  `remindersStreamProvider`, compute the suggestion list, and render a chip
  `Wrap` inside the existing tag `TkCard` (below the field row), shown only when
  non-empty; retire the `ponytail:` comment at 197-199.
- `test/tag_suggestions_test.dart` — **new**; sits alongside
  `test/add_edit_test.dart` (widget test of the same screen).

No home_screen, providers, repository, scheduler, notification, DB, or router
change.

## Steps

1. **Import the shared helper.** In `add_edit_reminder_screen.dart` add
   `import 'home_screen.dart' show distinctTags;` (both are presentation
   screens; no import cycle — home_screen does not import add/edit).
   `// ponytail:` importing one screen's pure helper into another beats copying
   the dedupe logic or hoisting it to a new util file for a second caller. If a
   third caller appears, move `distinctTags` to a shared domain/util file then.

2. **Compute the suggestion list in `build`.** After `final t = context.tk;`
   (near line 244), read the reminders and derive suggestions the *same* way the
   home chip row does — strip templates, then `distinctTags`:
   ```dart
   final suggestions = distinctTags([
     for (final r in ref.watch(remindersStreamProvider).value ?? const <Reminder>[])
       if (!r.isTemplate) r
   ]);
   ```
   `.value ?? []` keeps the field usable during the stream's loading/error
   microtask (no chips, no crash). Excluding templates mirrors home_screen's
   input exactly so the suggestion set equals the filterable set.
   `// ponytail:` no "hide the tag already typed" filter and no cap — a `Wrap`
   flows to a second line on its own; add a cap only if someone has 30+ tags.

3. **Render the chips inside the tag card.** Change the tag `TkCard`'s child
   (currently a single `Row`) to a `Column(crossAxisAlignment: start)` whose
   first child is the existing field `Row`, then — only
   `if (suggestions.isNotEmpty)` — a small gap and a `Wrap`:
   ```dart
   if (suggestions.isNotEmpty) ...[
     const SizedBox(height: 12),
     Wrap(
       spacing: 8,
       runSpacing: 8,
       children: [
         for (final tag in suggestions)
           GestureDetector(
             onTap: () => _tag.text = tag,   // fills the field; controller repaints it
             child: Container(
               padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
               decoration: BoxDecoration(
                 color: t.field,
                 borderRadius: BorderRadius.circular(20),
                 border: Border.all(color: t.line),
               ),
               child: Text(tag, style: body(13, FontWeight.w600, t.ink2)),
             ),
           ),
       ],
     ),
   ],
   ```
   No selected/active state — a suggestion just fills the field, it is not a
   filter. Setting `_tag.text` notifies the controller, so the `TextField`
   repaints without a `setState`.

4. **Retire the `ponytail:` comment (197-199).** Replace the "no autocomplete
   against existing tags … add suggestions only if typos become a complaint"
   text with a note that the field is still free text with no length cap, and
   that tap-to-fill suggestion chips (plan 23) now cover typo-avoidance —
   deliberately not live autocomplete/normalization. Keep `tag:` in the
   `Reminder(...)` exactly as-is (`trim-to-null`); **no** save-time change.

## Done when

- `test/tag_suggestions_test.dart` (new, widget test using the `add_edit_test.dart`
  harness shape — a fake repo + `SharedPreferences.setMockInitialValues({})` in
  setup, `remindersStreamProvider` overridden) passes:
  - **Chips show distinct existing tags, templates excluded:** override the
    stream with reminders tagged `work`, `home`, `work` (dup), one `null`, and
    one **template** tagged `archive`; open `/add`; the card shows tappable
    `work` and `home` chips, and **no** `archive` chip (template excluded, dup
    collapsed).
  - **Tapping a chip fills the field:** tap `work` → the `_tag` `TextField`
    reads `work`; tap `Save` → the fake repo's saved reminder has `tag == 'work'`.
  - **No tags → no chip row:** override the stream with only untagged reminders;
    open `/add`; the tag card renders the field but **no** suggestion chips.
- `flutter analyze` is clean; existing suites still pass — especially
  `test/add_edit_test.dart` (same screen) and `test/tags_test.dart`
  (`distinctTags` untouched).
- [ ] Manual (device/emulator): create reminders tagged "work" and "home"; open
  Add (or edit any reminder) → under the tag field, `work` and `home` chips
  appear → tap `home` → the field fills with "home" → Save → the reminder carries
  tag "home" and home's `home` filter chip narrows to it. With zero tagged
  reminders, the Add screen shows the tag field but no chips.

## Out of scope

- **Any save-time change:** no normalization, no case-insensitive merge, no
  dedupe of `Work`/`work`, no length cap change — storage is byte-for-byte what
  plan 08 does (`trim-to-null`). Chips are display + tap-to-fill only.
- **Live autocomplete / typeahead** as the user types — chips are the whole
  affordance.
- **A shared `TkChip` widget** or refactor of the three inline pill call sites
  (home `_TagChips`, `_QuickTimers`, this) — copies the few style lines locally.
- **Multi-tag, a tag table, rename/merge/colour, tag management** — still one
  free-text tag per reminder (plan 08's ceiling).
- **Deriving the distinct-tag set a second way** — this plan calls the existing
  `distinctTags`; if that logic ever changes, both surfaces change together.
