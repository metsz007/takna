---
status: in-progress
verified-by:
  - test/alarm_snooze_test.dart
---

# Plan 22 — Configurable ring-screen snooze presets

**Outcome:** The three quick-snooze preset chips on the full-screen alarm
screen (plan 05) stop being hardcoded `[5, 10, 30]` and instead read three
user-editable values from `SharedPreferences`, edited in Settings with the same
`TkSegmented` duration picker the "Default snooze" setting already uses. Unset
→ the old `5 / 10 / 30` defaults, so nothing changes for anyone who never opens
the new setting.

## Prereq

None new. Plan 05 (the chips) is done. No DB/schema change, no new dependency,
no scheduler/notification change. This is a UI + prefs change across two
existing screens, retiring the `ponytail:` debt comment at
`alarm_screen.dart:16-18` ("wire to a pref only if users ask").

## What already exists (traced)

- **The pattern to copy.** `settings_screen.dart:103-113` — "Default snooze" is a
  `TkSegmented<int>` (`options: const [5, 10, 15, 30]`, `labelOf: (v) => '$v min'`)
  whose `onChanged` does `await prefs.setInt('defaultSnooze', v)` then
  `setState`. The Settings screen already holds a `SharedPreferences? _prefs`
  loaded in `initState` (`_loadPrefs`, lines 51-54). Adding rows is pure copy of
  the block at 103-113 with new keys. `TkSegmented` lives at
  `lib/core/theme/widgets.dart:6`.
- **The chips today.** `alarm_screen.dart:18` `const _snoozePresets = [5, 10, 30]`,
  consumed in `build` at lines 186-205 (`for (final m in _snoozePresets)` →
  `Expanded`/`GestureDetector` chips labelled `'$m min'`, `onTap: () => _snooze(m)`)
  and the last-gap check at line 203. `_snooze(int minutes)` (121-128) is already
  parametrized (plan 05) — **no change to the snooze action itself.**
- **Async prefs read on the ring screen is already a solved shape.**
  `initState` already does `SharedPreferences.getInstance().then((prefs) {...})`
  for `speakTitle` (lines 74-80). The preset read piggybacks on the same API
  (the instance is a cached singleton, so a second `getInstance()` is free).

## The one honest tension (and the lazy resolution)

The approved spec says both "reuse the Default-snooze picker (`TkSegmented`)"
**and** "clamp values to 1–720 minutes at the input boundary." `TkSegmented`
picks from a fixed, curated option list, so it **cannot emit an out-of-range
value** — the 1–720 bound is satisfied *by construction* at the input, and the
`.clamp(1, 720)` on the ring-screen read is defense-in-depth against a stale or
hand-edited pref. We do **not** add a free-entry numeric field.

// ponytail: TkSegmented tops out at its largest curated option (~60 min), so a
// true 12-hour (720) preset isn't reachable through it. That's the price of
// reusing the existing widget as instructed. If someone actually needs
// hours-long snoozes, that's a numeric-entry field — say so and it's a
// follow-up, not this plan.

## Context (files this touches)

- `lib/features/reminders/presentation/screens/alarm_screen.dart` — retire the
  top-level `const _snoozePresets`; load the three prefs into state; build chips
  from state with a `[5, 10, 30]` fallback.
- `lib/features/settings/presentation/settings_screen.dart` — three
  `TkSegmented<int>` rows (one row group) in the existing "Defaults" `TkCard`.
- `test/alarm_snooze_test.dart` — **updated** (not new): seed prefs via
  `SharedPreferences.setMockInitialValues`, assert chips read them, assert the
  clamp and the unset-fallback.

No repository, scheduler, DB, notification-service, router, or `add_edit` change.

## Steps

1. **Prefs keys.** Use `snoozePreset1` / `snoozePreset2` / `snoozePreset3`
   (int), defaulting to `5 / 10 / 30` when absent. No migration — absent means
   fallback everywhere.

2. **Ring screen reads the prefs (`alarm_screen.dart`).**
   - Delete the `const _snoozePresets = [5, 10, 30]` block (lines 16-18) and its
     `ponytail:` comment.
   - Add a state field: `List<int> _presets = const [5, 10, 30];` (the fallback
     is the initial value, so chips render correctly for the microtask window
     before prefs resolve — same fail-safe idiom as `_challenge`).
   - In `initState`, load and clamp:
     ```dart
     SharedPreferences.getInstance().then((prefs) {
       if (!mounted) return;
       int p(String k, int d) => (prefs.getInt(k) ?? d).clamp(1, 720);
       setState(() => _presets =
           [p('snoozePreset1', 5), p('snoozePreset2', 10), p('snoozePreset3', 30)]);
     });
     ```
     // ponytail: separate tiny load rather than folding into the speakTitle
     // block (which is gated on a non-empty title) — getInstance is cached, so
     // the second call is free and the presets always load.
   - In `build`, replace both `_snoozePresets` references (lines 187, 203) with
     `_presets`. The chip loop, labels (`'$m min'`), and `_snooze(m)` tap are
     otherwise unchanged.

3. **Settings rows (`settings_screen.dart`).** In the "Defaults" `TkCard`
   (after the "Default snooze" block at 103-113, before the divider), add a
   "Snooze presets" group: a label `Text('Snooze presets', ...)` then three
   `TkSegmented<int>` pickers (labelled 1st / 2nd / 3rd, small gap between),
   each a verbatim copy of the Default-snooze block with its own key:
   ```dart
   TkSegmented<int>(
     options: const [5, 10, 15, 30, 60],
     value: prefs.getInt('snoozePreset1') ?? 5,
     labelOf: (v) => '$v min',
     onChanged: (v) async { await prefs.setInt('snoozePreset1', v); setState(() {}); },
   ),
   ```
   Repeat for `snoozePreset2` (default 10) and `snoozePreset3` (default 30).
   // ponytail: `options: const [5, 10, 15, 30, 60]` — one curated in-range list
   // reused for all three slots; the whole set is within 1–720 so the input
   // boundary is clamped by construction. No new widget, no dialog. Duplicate
   // picks across slots are allowed and harmless (two identical chips) — no
   // dedupe.

## Done when

- `test/alarm_snooze_test.dart` (updated) passes. It seeds prefs **before**
  pumping via `SharedPreferences.setMockInitialValues({...})`, then keeps the
  plan-05 `_FakeRepo` / `_FakeNotificationService` / `MethodChannel` harness.
  Cases (payload stays `'0|5|rid|Take pills'`):
  - **Custom presets render and fire:** with
    `{'snoozePreset1': 20, 'snoozePreset2': 25, 'snoozePreset3': 45}`, after the
    2s pump the chips read `'20 min' / '25 min' / '45 min'`; tapping `'25 min'`
    records `snooze('rid', 25)`.
  - **Clamp at the boundary:** with `{'snoozePreset3': 9999, 'snoozePreset1': 0}`,
    the chips show `'720 min'` and `'1 min'` (clamped), and tapping the clamped
    chip snoozes by the clamped value.
  - **Unset → legacy defaults:** with `setMockInitialValues({})`, chips are
    `'5 min' / '10 min' / '30 min'` and tapping `'30 min'` records
    `snooze('rid', 30)` (preserves plan-05 behavior).
  - **Big button unchanged:** tapping `'Snooze 5 min'` still records
    `snooze('rid', 5)` from the payload default (not a preset).
- `flutter analyze` clean.
- Existing suites still green — `test/notification_action_test.dart` and
  `test/detail_snooze_test.dart` (other snooze surfaces) are untouched.
- [ ] Manual (device/emulator): Settings → Defaults → set the three snooze
  presets to non-default values (e.g. 15 / 30 / 60) → let an alarm ring
  full-screen → the three chips show 15 / 30 / 60 → tap one → screen closes and
  the reminder shows `SNOOZED` at now + that many minutes. Reinstall-fresh (or
  never opening the setting) still shows 5 / 10 / 30.

## Out of scope

- **A preset editor** (add / remove / reorder / variable count) — exactly three
  fixed slots.
- **Free-entry numeric input** or reaching arbitrary values up to 720 through
  the UI — `TkSegmented`'s curated options cap below that; the clamp only
  guards stored values. Add a numeric field only if asked.
- **The notification-shade snooze action** — still the reminder's saved default
  (static Android action; unchanged since plan 05).
- **The per-reminder `snoozeMinutes`** (the big button's value) — a preset is a
  one-shot ring-screen choice, never written back to the reminder.
- Any DB/schema change, new dependency, or scheduler/reliability change.
