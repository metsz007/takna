import 'dart:math';

/// A dismiss challenge: a problem to display and the integer that solves it.
typedef MathChallenge = ({String prompt, int answer});

/// Deterministic from [seed] (same seed → same problem, for tests and to
/// keep a re-render stable). Difficulty is fixed by construction: either a
/// two-digit addition or a small multiplication — bounded so a half-asleep
/// user can still solve it, not a brain-teaser.
MathChallenge generateMathChallenge(int seed) {
  final r = Random(seed);
  if (r.nextBool()) {
    final a = 10 + r.nextInt(90); // 10..99
    final b = 10 + r.nextInt(90);
    return (prompt: '$a + $b', answer: a + b);
  }
  final a = 2 + r.nextInt(11); // 2..12
  final b = 2 + r.nextInt(11);
  return (prompt: '$a × $b', answer: a * b);
}
// ponytail: one fixed difficulty band, math only. No per-reminder
// difficulty setting — bump the band only if users ask.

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
// ponytail: data record (`{prompt, expected, numeric}`), not a validator
// closure or a subclass hierarchy — two kinds don't earn polymorphism. The
// math branch reuses `generateMathChallenge` untouched; `numeric` folds the
// only two behaviour differences (keyboard, compare) into one bool. The math
// `prompt` now carries its own " = ?" so the panel shows `prompt` verbatim for
// both kinds. Shake would add a `'shake'` case here + a sensor dependency —
// deferred until a user asks (plan 33 Out of scope).
