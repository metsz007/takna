---
status: in-progress
verified-by:
  - test/reminder_templates_test.dart
---

# Plan 21 — Reminder templates ("New from template")

**Outcome:** A reminder can be saved as a **template** — a reusable shape that
never fires and never appears in the home list — and a "Templates" screen (from
Settings) lists them so the user can start a fresh reminder from one in a couple
of taps or edit/delete the template itself. Instantiating a template reuses the
existing `/add?copy=<id>` duplicate path unchanged, so the only genuinely new
machinery is one boolean column that hides a reminder from home and the
scheduler.

## Prereq

None new. No new dependency. One schema bump (10 → 11) + a `build_runner` regen
of `database.g.dart`. Saving/instantiating goes through the existing
`ReminderRepository.save` and `/add?copy=` paths untouched.

## The honest question: what does a template add over Duplicate?

Plan 09 already gives us Duplicate: `/add?copy=<id>` seeds the add form from any
existing reminder and saves a fresh sibling. So **instantiation is already
solved** — a template is instantiated by exactly the same `?copy=` path, with
zero new seeding logic.

What Duplicate does **not** give:

1. **A shape that doesn't fire.** Duplicate's source is a live, enabled reminder
   sitting in your list, ringing on schedule. A template is a shape you keep
   *without* it ringing (e.g. "Gym A / Gym B / Gym C", a medication regimen you
   rotate, a trip-packing reminder you re-arm a few times a year).
2. **A shape that isn't clutter.** A disabled reminder (`isEnabled=false`) still
   renders on the home list — as a row with a computed next time and an off
   toggle (`home_screen.dart` `_HomeList` builds `nextAt` for *every* reminder,
   enabled or not). So "just pause it" is not a template: it stays in your face.

So the template feature = **a hidden, non-firing pool of copy-sources, plus a
place to see and instantiate them.** The instantiation itself is Duplicate.

### Why not the zero-schema convention (`tag='template'` + `isEnabled=false`)

Tempting — no migration. Rejected:

- **It collides with real user data.** `tag` is the user-facing home filter
  (plan 08: `distinctTags` → filter chips). A reserved `'template'` tag would
  show up as a filter chip and forbid the user a genuine "template" tag, and
  we'd have to special-case it out of `distinctTags`, the visible list, *and*
  the chip row.
- **`isEnabled=false` doesn't hide from home** (see point 2 above), so we'd
  *still* need a home-list filter — more special-casing than one boolean.
- Overloading two columns to mean a third thing is exactly the "clever at 3am"
  trap. One honestly-named boolean is smaller and clearer.

### Chosen: one `isTemplate` boolean column

A template is a `Reminder` with `isTemplate = true`:

- **Excluded from the scheduler** at the DB layer — `getEnabled()` gains
  `& isTemplate.not()`, so a template never fires even if `isEnabled` is somehow
  true. This is the one load-bearing filter.
- **Excluded from home** — filtered in-memory in `_HomeList` (not in
  `watchAll()`, see below).
- **Instantiated via `/add?copy=<id>`** — reused verbatim from plan 09. The copy
  must *not* itself be a template, which falls out of treating `isTemplate` like
  the other identity fields in `_fillFrom` (carried on edit, dropped on copy).
- **Managed** on a thin `/templates` screen listing `isTemplate` rows, reached
  from a Settings tile.

// ponytail: reuse `/add?copy=` for instantiation and `/edit/:id` for editing —
// templates are just reminders with a flag. The only new surfaces are one
// column, one Settings tile, and one list screen. No new save path, no new
// repository method, no new provider.

### Why `watchAll()` stays unfiltered (subtle, load-bearing)

`watchAll()` feeds three things: `remindersStreamProvider` (home + detail-refresh
+ alarm report) **and** `getAll()` → `encodeBackup` (export). If we filtered
templates out of `watchAll()`, **backups would silently drop templates**. So
`watchAll()` returns everything; home and the alarm report filter templates
**in memory**, and the templates screen reuses the same stream filtered the
other way. Only `getEnabled()` (scheduler) filters at the DB layer, because that
one must never see a template.

## Context (files this touches)

- `lib/core/database/database.dart` — add
  `BoolColumn get isTemplate => boolean().withDefault(const Constant(false))();`
  (after `nagMinutes`/`dismissedUntil`, ~line 37), bump `schemaVersion` 10 → 11,
  add `if (from < 11) await m.addColumn(reminders, reminders.isTemplate);`, and
  add `& t.isTemplate.not()` to `getEnabled()`'s `where`. Regenerate
  `database.g.dart`.
- `lib/core/database/backup.dart` — `decodeBackup` already injects defaults for
  columns absent from older exports (`nagMinutes: 0`); add `'isTemplate': false`
  to that same default-injection map so pre-v11 backups still restore.
- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  a `bool _isTemplate = false;` state field; an optional `initialTemplate`
  constructor arg (so `/add?template=1` pre-arms it); a "Save as template"
  toggle card (mirrors the existing Alert-style / Nag `TkSegmented` cards);
  `isTemplate: _isTemplate` added to the `Reminder(...)` built in `_save`; and
  in `_fillFrom`, `_isTemplate = r.isTemplate;` inside the **`if (!asCopy)`**
  block so a *copy* of a template starts as a normal reminder while an *edit*
  preserves template-ness.
- `lib/core/router/router.dart` — the `/add` GoRoute passes
  `initialTemplate: s.uri.queryParameters['template'] == '1'` (null/absent →
  false → unaffected). Add a `/templates` GoRoute rendering `TemplatesScreen`.
- `lib/features/reminders/presentation/screens/home_screen.dart` — in
  `_HomeList.build`, drop templates once at the top:
  `final reminders = [for (final r in this.reminders) if (!r.isTemplate) r];`
  (or filter `visible`), so hero/sections/tags never see a template.
- `lib/features/reminders/presentation/screens/templates_screen.dart` — **new**;
  reuses `remindersStreamProvider` filtered to `isTemplate`, a row list, a "New
  template" button → `/add?template=1`.
- `lib/features/settings/presentation/settings_screen.dart` — one `_dataRow`
  ("Templates", `Icons.dashboard_customize_outlined`) → `context.push('/templates')`,
  in the existing Reliability/Data card group (reuse `_dataRow`, no new widget).
- `lib/features/reminders/domain/alarm_report.dart` — filter templates out of
  its input (`reminders.where((r) => !r.isTemplate)`) so a non-firing shape
  isn't counted/graded in the reliability report. // ponytail: one-line guard;
  verify the exact call site in `alarmReportProvider` (`getAll()` returns
  templates too).
- **All `Reminder(...)` literals gain `isTemplate:`.** `isTemplate` is a
  non-nullable `withDefault` column, so — exactly like the existing `isEnabled`
  / `isAlarm` / `nagMinutes` — its Dart field is **required** in the generated
  constructor. `_save` and every test helper/seed that builds a `Reminder`
  directly must add `isTemplate: false` (or the real value). Most test files
  route through one local `_r`/seed helper, so this is ~a dozen mechanical
  one-word edits, not per-call. // ponytail: chose non-nullable to match the
  codebase's other flag columns and dodge the null-semantics trap in a
  `IS NOT TRUE` filter; the churn is mechanical and compiler-caught.
- `test/reminder_templates_test.dart` — **new** (in-memory `AppDatabase` +
  `_FakeNotifications` from `scheduler_test.dart`; `_FakeRepo` widget harness
  from `duplicate_reminder_test.dart`).

Not touched: `scheduler.dart` (it reads `getEnabled()`, which now excludes
templates — zero scheduler-code change), `reminder_repository.dart` (save/copy
paths unchanged), notifications, the widget snapshot (`pushNextReminder` gets
`getEnabled()`'s already-filtered list).

## Steps

1. **Schema.** In `database.dart` add
   `BoolColumn get isTemplate => boolean().withDefault(const Constant(false))();`,
   bump `schemaVersion` to `11`, add
   `if (from < 11) await m.addColumn(reminders, reminders.isTemplate);`, and
   change `getEnabled()` to
   `(select(reminders)..where((t) => t.isEnabled & t.isTemplate.not())).get();`.
   Regenerate: `dart run build_runner build --delete-conflicting-outputs`.

2. **Backup default injection.** In `decodeBackup`, extend the default map:
   `Reminder.fromJson({'nagMinutes': 0, 'isTemplate': false, ...r as Map<String, dynamic>})`.
   New exports carry `isTemplate` via `toJson`; older ones default to a normal
   reminder.

3. **Add/edit form — accept + carry the flag.**
   - Constructor: `this.initialTemplate = false;` and
     `_isTemplate = widget.initialTemplate;` seeded in `initState`/`_load`
     (create mode only — `_fillFrom` overrides it in edit mode).
   - `_fillFrom`: inside `if (!asCopy) { ... }` add `_isTemplate = r.isTemplate;`
     (identity-field behaviour: an **edit** of a template stays a template; a
     **copy** of a template leaves `_isTemplate` at its create-mode default of
     `false` → a real new reminder). Copy explicitly must NOT carry it.
   - `_save`: add `isTemplate: _isTemplate,` to the `Reminder(...)`.
   - UI: a "Save as template" `TkCard` with a `TkSegmented<bool>`
     (`options: [false, true]`, `labelOf: (v) => v ? 'Template' : 'Reminder'`)
     styled like the Alert-style card; place it near the bottom (before the
     Delete row). // ponytail: reuse `TkSegmented`, no new toggle widget.

4. **Router.** `/add` pageBuilder: pass
   `initialTemplate: s.uri.queryParameters['template'] == '1'`. Add:
   ```dart
   GoRoute(
       path: '/templates',
       pageBuilder: (_, s) => _fadePage(s, const TemplatesScreen(), slide: true)),
   ```

5. **Templates screen (new).** A `ConsumerWidget` that
   `ref.watch(remindersStreamProvider)` and filters `where((r) => r.isTemplate)`
   (reuse the existing stream — no new provider). For each template render a
   `TkCard` row (title + `recurrenceLabel(r.rruleString)` badge, mirroring
   `_ReminderRow`'s styling) whose tap does
   `context.push('/add?copy=${r.id}')` (start a new reminder from it). Add a
   trailing edit affordance (`Icons.edit_outlined` → `/edit/${r.id}`) so the
   template itself is editable/deletable (the edit screen already has Delete and
   now preserves the flag on save). Empty state: a short "No templates yet — save
   any reminder as a template" line. A header "New template" button →
   `context.push('/add?template=1')`. // ponytail: one screen serves both
   instantiate and manage; no bottom-sheet picker + separate manager.

6. **Settings tile.** In the Data (or Reliability) `TkCard`, add
   `_dataRow(Icons.dashboard_customize_outlined, 'Templates', () => context.push('/templates'))`
   (reuse `_dataRow`; add a `divider: true` to the row above if needed).

7. **Home + report filters.** In `_HomeList.build`, exclude templates before any
   hero/section/tag computation. In `alarm_report`'s input, exclude templates so
   a non-firing shape isn't graded.

8. **Reminder literals.** Add `isTemplate: false` to `_save`'s `Reminder(...)`
   and to every test helper/seed that constructs a `Reminder` (compiler flags
   each). New reminders and copies default to `false`.

## Done when

- `test/reminder_templates_test.dart` (new) passes:
  - **Scheduler ignores templates (DB, in-memory `AppDatabase` + `_FakeNotifications`):**
    upsert one enabled *future* normal reminder and one enabled *future* template
    (`isTemplate: true`); after `reconcile()`, `getEnabled()` returns only the
    normal one and `notifications.scheduled` never contains the template's id.
    Flipping the template's `isTemplate` off (and reconciling) *does* schedule
    it — proving the flag, not some incidental field, is what excludes it.
  - **Copy of a template is a normal reminder (widget, `_FakeRepo` harness from
    `duplicate_reminder_test.dart`):** seed a template
    (`isTemplate: true, isEnabled: true`), render
    `AddEditReminderScreen(copyFromId: 'tid')`, tap **Save**, and assert
    `repo.saved!.isTemplate == false`, `saved.id != 'tid'`, `saved.isEnabled == true`
    (a fresh, active, non-template reminder).
  - **"Save as template" writes the flag (widget):** render
    `AddEditReminderScreen(initialTemplate: true)` (or `/add?template=1`), Save,
    assert `repo.saved!.isTemplate == true`.
  - **Editing a template preserves the flag (widget):** seed a template, render
    `AddEditReminderScreen(reminderId: 'tid')`, Save without touching the toggle,
    assert `repo.saved!.isTemplate == true` (edit carries the identity field);
    then flip the segmented control to "Reminder", Save, assert
    `saved.isTemplate == false` (convert-back works).
  - **Home hides templates (unit on `_HomeList`'s filter, or reuse the home
    widget test harness):** a list with one normal + one template yields exactly
    one home row and the template's title is absent.
- `flutter analyze` clean; all existing suites still pass after the
  `isTemplate:` additions — `database_default_test` still holds (`isTemplate`
  defaults to `false`), `scheduler_test` unchanged in behavior (its reminders
  are non-templates), `backup_test` round-trips the new field and restores a
  pre-v11 backup via the injected default.
- [ ] Manual (device/emulator): create a reminder, toggle **Save as template**,
      Save → it does **not** appear on home and never rings. Settings →
      **Templates** lists it. Tap it → the add form opens pre-filled as a *new*
      reminder (new-reminder header, template toggle OFF) → change the title →
      Save → home shows the new reminder (and it schedules); the template is
      still in the Templates list, unchanged.
- [ ] Manual: from Templates, edit the template (change its title) → Save → still
      a template, still hidden from home. Delete it from the edit screen → it
      leaves the Templates list.
- [ ] Manual: export a backup with a template present, wipe, import → the
      template is restored (proves `watchAll()`/export still carries templates).

## Out of scope

- **Auto-naming or "(from template)" suffixes** — the copy opens for editing; the
  user renames if they want. // ponytail: no string munging.
- **A template category/folder system, ordering, or search** — a flat list is
  plenty until someone has dozens.
- **A bottom-sheet template picker on the FAB / add screen** — the Templates
  screen (tap-to-instantiate) covers it; add a picker shortcut only if the extra
  navigation hop becomes a real complaint.
- **Sharing/exporting a single template** — export/import already carries
  templates as ordinary rows; per-template share is YAGNI.
- **Any scheduler, notification, or new-repository-method change** — templates
  ride entirely on the existing `getEnabled()` filter and the `/add?copy=` path.
