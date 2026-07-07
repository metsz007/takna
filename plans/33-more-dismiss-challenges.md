---
status: in-progress
verified-by:
  - test/challenge_test.dart
  - test/alarm_challenge_test.dart
---

# Plan 33 — More dismiss challenges (typed-phrase)

**Outcome:** A reminder's Dismiss challenge gains a second kind — **Type
phrase**: the ring screen shows a short wake-friendly phrase ("wake up now")
and the big Dismiss button won't dismiss until the user retypes it
(case-insensitive). Add/edit's "Dismiss challenge" control goes from a two-way
`Off / Solve math` toggle to a three-way `Off / Math / Type phrase` picker. This
lands entirely in the existing seams plan 13 built: the `challenge` text column
(already `null` / `'math'`; now also `'typed'` — **no migration**, the column is
already nullable text for exactly this), the pure `challenge.dart` generator, and
the ring-screen input panel. Scheduler, notification service, and the payload
format stay untouched. **Shake-to-dismiss is deliberately not built** (it would
add `sensors_plus` — see Out of scope; plan 13 already ruled it out).

## SAFETY (inherited from plan 13 — do not weaken)

**Snooze must always work without solving the challenge.** The typed-phrase
challenge gates **Dismiss only**, exactly like math. The quick-snooze presets and
the big "Snooze N min" button stay fully functional and ungated the entire time a
challenge panel is showing. A challenge that could trap someone with a ringing
alarm they can't silence is a defect. This is already asserted for math
(`test/alarm_challenge_test.dart:154-173`) and is re-asserted for typed here.

## Prereq

None new. Plan 13 (**done**) shipped the `challenge` column, the pure generator,
the ring-screen input panel, and the add/edit card; plan 24 (**done**) confirmed
the same `getById` read path this reuses. **No schema/DB change** — `challenge` is
already `text().nullable()` and plan 13 chose text-not-bool *specifically* so a
`'typed'`/`'shake'` value needs no second migration
(`database.dart` challenge column comment; plan 13 "Design decisions"). No new
dependency. No scheduler/notification/payload change.

## What already exists (traced)

- **The challenge is a plain string on the reminder row, resolved once.**
  `alarm_screen.dart:33` holds `String? _challenge`, set inside the single
  existing `getById(...).then` at `alarm_screen.dart:68-79`
  (`_challenge = r?.challenge;`, line 75) — the same one read that also resolves
  `soundKey` and `notes`. A deleted/missing row → `_challenge` stays null → no
  gate (fail **open** toward being able to dismiss). This plan adds no new read.
- **The gate is one `!= 'math'` check.** `alarm_screen.dart:308-318` — the big
  Dismiss button's `onTap`: `if (_challenge != 'math') { _dismiss(); return; }`
  (line 312), else `setState(() => _pending = generateMathChallenge(...))`
  (lines 316-317). `_dismiss()` (lines 113-127) is the real dismissal and is
  unchanged — it only ever runs on a correct answer.
- **The input panel is already generic-shaped.** `alarm_screen.dart:242-288`
  renders when `_pending != null`: a prompt `Text('${_pending!.prompt} = ?',
  key: Key('challengePrompt'), …)` (lines 250-252), a `TextField` (numeric
  keyboard, autofocus, lines 254-269), and a "Check" button wired to
  `_checkAnswer` (line 272). `_pending` is `MathChallenge? _pending`
  (`alarm_screen.dart:39`); `_checkAnswer` (lines 129-139) compares
  `int.tryParse(_answer.text.trim()) == _pending!.answer`, and on a wrong answer
  regenerates + clears so the same value can't be resubmitted.
- **The generator is pure and already flagged for this.**
  `challenge.dart:10-20` is `generateMathChallenge(int seed)` →
  `({String prompt, int answer})`, deterministic, Flutter-free. Its own ponytail
  note (`challenge.dart:21-23`) literally says: *"No typed-phrase/shake variants —
  add a new branch here keyed off the `challenge` string only if users ask."*
  This plan is that branch.
- **Add/edit already writes the string, gated to alarm mode.**
  `add_edit_reminder_screen.dart:50` (`String? _challenge`), read in `_fillFrom`
  at line 143 (`_challenge = r.challenge;`), written in `_save` at line 200
  (`challenge: _challenge,`), and edited by the `if (_isAlarm)` `TkCard` at
  lines 627-651 — a `TkSegmented<bool>` (options `[false, true]`, label
  `Off`/`Solve math`, `value: _challenge == 'math'`, `onChanged: … v ? 'math' :
  null`). This is the one control that changes shape.

## Context (files this touches)

- `lib/features/reminders/domain/challenge.dart` — add a `Challenge` record type,
  a small `const` phrase list, and a `generateChallenge(String kind, int seed)`
  that returns math **or** typed as a uniform `({prompt, expected, numeric})`.
  `generateMathChallenge`/`MathChallenge` stay (reused internally + still unit
  tested).
- `lib/features/reminders/presentation/screens/alarm_screen.dart` — change
  `_pending` to `Challenge?`; call `generateChallenge(_challenge!, …)` in the gate
  and in `_checkAnswer`'s regenerate; make `_checkAnswer` compare numeric vs text;
  make the panel's prompt/keyboard read from `_pending`.
- `lib/features/reminders/presentation/screens/add_edit_reminder_screen.dart` —
  swap the `TkSegmented<bool>` for a `TkSegmented<String?>` with three options.
  `_fillFrom`/`_save`/state are already string-typed — no change there.
- `test/challenge_test.dart` — add `generateChallenge` cases (typed determinism,
  phrase membership, math wrapper still correct).
- `test/alarm_challenge_test.dart` — **extend** (its `_pump(tester, challenge:
  …)` helper already parametrizes the kind) with typed-phrase cases.

No DB/schema, no `database.g.dart` regen, no scheduler, no notification-service,
no repository, no payload change.

## Steps

1. **Generator — `challenge.dart`.** Keep `generateMathChallenge`/`MathChallenge`
   as-is. Above/below it add the uniform type, a phrase list, and the dispatcher:
   ```dart
   /// A ready-to-show dismiss challenge for the ring screen: the text to
   /// display, the expected input, and whether input is numeric (math) or free
   /// text (typed phrase). `numeric` drives both the keyboard and the compare.
   typedef Challenge = ({String prompt, String expected, bool numeric});

   // Short, wake-friendly phrases — easy to type on a locked phone, not
   // tongue-twisters. Lowercase; the compare is case-insensitive.
   const _phrases = [
     'wake up now',
     'rise and shine',
     'time to get up',
     'out of bed',
     'good morning',
     'up and at it',
   ];

   /// Builds the challenge named by [kind] ('math' or 'typed'), seeded so a
   /// re-render is stable and tests are deterministic. Any other value falls
   /// back to math — the ring screen only ever passes 'math'/'typed'.
   Challenge generateChallenge(String kind, int seed) {
     if (kind == 'typed') {
       final phrase = _phrases[Random(seed).nextInt(_phrases.length)];
       return (prompt: phrase, expected: phrase, numeric: false);
     }
     final m = generateMathChallenge(seed);
     return (prompt: '${m.prompt} = ?', expected: '${m.answer}', numeric: true);
   }
   ```
   // ponytail: data record (`{prompt, expected, numeric}`), not a validator
   // closure or a subclass hierarchy — two kinds don't earn polymorphism. The
   // math branch reuses `generateMathChallenge` untouched; `numeric` folds the
   // only two behaviour differences (keyboard, compare) into one bool. Note the
   // math `prompt` now carries its own " = ?" so the panel shows `prompt`
   // verbatim for both kinds. Update the old ponytail note at the bottom (the
   // "add a branch when users ask" one) — this is that branch.

2. **Ring screen — `_pending` type + gate (`alarm_screen.dart`).** Change the
   field at line 39 from `MathChallenge? _pending;` to `Challenge? _pending;`. In
   the Dismiss `onTap` (lines 308-318), widen the gate so **any** known challenge
   kind opens the panel and everything else dismisses at once (keeps fail-open for
   `null` **and** for any unknown/future value — never fail *closed*):
   ```dart
   onTap: () {
     if (_challenge != 'math' && _challenge != 'typed') {
       _dismiss();
       return;
     }
     setState(() => _pending = generateChallenge(
         _challenge!, DateTime.now().microsecondsSinceEpoch));
   },
   ```

3. **Ring screen — `_checkAnswer` (lines 129-139).** Compare numeric vs text off
   `_pending`, and regenerate the same kind on a wrong answer:
   ```dart
   void _checkAnswer() {
     final input = _answer.text.trim();
     final ok = _pending!.numeric
         ? int.tryParse(input) == int.tryParse(_pending!.expected)
         : input.toLowerCase() == _pending!.expected.toLowerCase();
     if (ok) {
       _dismiss();
       return;
     }
     // Wrong: keep ringing, clear, regenerate (fresh seed) so the same value —
     // and, for typed, possibly a fresh phrase — can't be blindly resubmitted.
     setState(() => _pending = generateChallenge(
         _challenge!, DateTime.now().microsecondsSinceEpoch));
     _answer.clear();
   }
   ```
   // ponytail: `_challenge!` is non-null here — `_pending` is only ever set in
   // step 2, which requires `_challenge` == 'math'/'typed'. Case-insensitive
   // typed compare so a groggy caps-lock still passes.

4. **Ring screen — panel prompt + keyboard (lines 250-269).** The math prompt now
   includes its own " = ?" (step 1), so drop the hardcoded suffix and read the
   keyboard/hint from `_pending`:
   ```dart
   Text(_pending!.prompt,
       key: const Key('challengePrompt'),
       textAlign: TextAlign.center,
       style: body(20, FontWeight.w700, heroInk)),
   ```
   and on the `TextField` swap `keyboardType: TextInputType.number` for
   `keyboardType: _pending!.numeric ? TextInputType.number : TextInputType.text`,
   set `hintText: _pending!.numeric ? 'Answer' : 'Type the phrase'`, and for the
   typed case suppress autofill fighting the exact match:
   `autocorrect: _pending!.numeric ? true : false` and
   `enableSuggestions: _pending!.numeric ? true : false`.
   // ponytail: same one panel, same one `_answer` controller, same Check button
   // — only the keyboard/hint/prompt vary. No second render branch, no second
   // input widget. `Key('challengePrompt')` stays on the prompt Text so the
   // existing widget test still finds it (for typed, its text IS the phrase to
   // retype).

5. **Add/edit — three-way picker (`add_edit_reminder_screen.dart:642-648`).**
   Replace the `TkSegmented<bool>` with a `TkSegmented<String?>`; state/`_fillFrom`
   /`_save` are already string-typed so nothing else changes:
   ```dart
   TkSegmented<String?>(
     options: const [null, 'math', 'typed'],
     value: _challenge,
     labelOf: (v) => switch (v) {
       'math' => 'Math',
       'typed' => 'Type phrase',
       _ => 'Off',
     },
     onChanged: (v) => setState(() => _challenge = v),
   ),
   ```
   // ponytail: `_challenge` already IS the segment value (a nullable string) —
   // this drops the bool⇄string translation plan 13 needed for a two-way toggle.
   // The card stays inside the existing `if (_isAlarm)` guard (line 629); a
   // challenge is meaningless without the ring screen. Icon left as-is.

## Done when

- `test/challenge_test.dart` (extended, pure — no widgets/channels):
  - **Typed is deterministic:** `generateChallenge('typed', 42)` equals
    `generateChallenge('typed', 42)` (same `prompt`/`expected`/`numeric`).
  - **Typed prompt is a real phrase, non-numeric:** for a spread of seeds
    (e.g. 0..99), `generateChallenge('typed', seed).expected` is in the phrase
    list, `prompt == expected`, and `numeric == false`.
  - **Math wrapper still agrees with the raw generator:** for that spread,
    `generateChallenge('math', seed)` has `numeric == true`, `prompt` ends with
    `' = ?'`, and `int.parse(expected) == generateMathChallenge(seed).answer` —
    proving the wrapper didn't drift from `generateMathChallenge` (whose own
    determinism/bounds tests at `challenge_test.dart:5-36` stay green).
- `test/alarm_challenge_test.dart` (extended — reuses the existing `_FakeRepo` /
  `_FakeScheduler` / `_pump(tester, challenge: …)` / `takna/settings` stub;
  `challenge: 'typed'`):
  - **Right phrase dismisses:** tap Dismiss → `Key('challengePrompt')` shows a
    phrase; read its text, `enterText` that exact phrase, tap Check → after
    `pumpAndSettle`, `repo.dismissed == ['rid']` and `find.byType(AlarmScreen)` is
    `findsNothing` (same effect as an un-challenged/math dismiss).
  - **Case-insensitive:** with a fresh pump, enter the phrase **uppercased** →
    still dismisses (guards the `.toLowerCase()` compare).
  - **Wrong phrase does not dismiss:** enter `'definitely wrong'` → tap Check →
    `repo.dismissed` empty, `AlarmScreen` still shown, a prompt still present.
  - **SAFETY — snooze ungated with typed:** without solving, tap the `'10 min'`
    preset → `repo.calls == [(id: 'rid', minutes: 10)]`, `repo.dismissed` empty.
  - Existing **math** cases (`alarm_challenge_test.dart:122-185`) stay green
    unchanged — the widened gate still admits `'math'`, the prompt still carries
    `' = ?'` so `_promptAnswer` (lines 110-119) still parses, and
    `challenge: null` still dismisses immediately with no prompt.
- `flutter analyze` clean; all existing suites still pass — in particular
  `test/alarm_dismiss_test.dart`, `test/alarm_snooze_test.dart`,
  `test/alarm_notes_test.dart`, and `test/database_default_test.dart` (no schema
  change, new column value is just another string).
- [ ] Manual (Android device/emulator): edit an alarm-mode reminder → the
  "Dismiss challenge" card now offers `Off / Math / Type phrase`; pick
  `Type phrase`, save. Let it ring full-screen → tapping Dismiss shows a phrase
  and a text keyboard; a wrong retype keeps it ringing; typing the phrase (any
  casing) dismisses and returns home.
- [ ] Manual (SAFETY): on that same ringing typed-phrase alarm, tap a Snooze
  preset (or the big Snooze button) **without** retyping the phrase → it snoozes
  and closes.
- [ ] Manual: switch a reminder's challenge back to `Math` → still shows the math
  problem and numeric keypad (no regression); set to `Off` → Dismiss fires on the
  first tap; switch Alert style to Notification → the card disappears.

## Out of scope

- **Shake-to-dismiss.** It needs an accelerometer stream — a new `sensors_plus`
  dependency for a single challenge kind, in a codebase that is deliberately
  dependency-frugal (CLAUDE.md stack list) and where plan 13 already recorded
  *"Shake would add a sensor dependency (`sensors_plus`) — explicitly not worth
  it."* Typed-phrase needs **zero** new deps, so it ships alone.
  // ponytail: deferred, not forgotten. `challenge` is already a free-text column,
  // so shake is a future `'shake'` value + a `case 'shake'` in `generateChallenge`
  // + a sensor listener on the ring screen — no migration, no picker rework.
  // Add it only if a user actually asks and accepts the dependency.
- **Editable / custom phrases, per-reminder phrase choice, or a phrase-length
  setting.** One fixed built-in list, one phrase per attempt (regenerated on a
  wrong try) — mirrors math's "one fixed band, one problem".
- **Per-reminder difficulty or multi-step challenges** — unchanged from plan 13.
- **The notification-shade Dismiss bypass** — same known, documented limitation
  plan 13 left ("The shade Dismiss bypass"); typed-phrase changes nothing about
  it (the ring screen already cancels the shade notification on launch).
- **Any scheduler, notification-service, payload, or DB/schema change** — the
  `challenge` column already exists and already holds an arbitrary string.
- **Gating Snooze in any way** — snooze is never blocked (SAFETY).
