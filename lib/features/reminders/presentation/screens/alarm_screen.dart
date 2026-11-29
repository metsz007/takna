import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/notifications/notification_service.dart';
import '../../../../core/theme/theme.dart';
import '../../domain/challenge.dart';
import '../../domain/recurrence.dart';
import '../providers.dart';

/// Full-screen ringing UI, launched over the lock screen by the
/// notification's full-screen intent (payload arrives via route extra).
class AlarmScreen extends ConsumerStatefulWidget {
  const AlarmScreen({super.key, required this.payload});
  final String? payload;

  @override
  ConsumerState<AlarmScreen> createState() => _AlarmScreenState();
}

class _AlarmScreenState extends ConsumerState<AlarmScreen> {
  static const _native = MethodChannel('takna/settings');
  final _tts = FlutterTts();
  Timer? _speak;
  late Timer _tick;
  // null = off / not yet loaded; 'math'/'typed' = gate Dismiss behind a
  // challenge. Looked up async, so there's a microtask window where it's null.
  String? _challenge;
  // The reminder's notes, resolved from the same getById as soundKey/challenge.
  // null = none or not-yet/unresolved → nothing renders (title-only screen).
  String? _notes;
  // Flash-on-ring (accessibility): pulse the screen + camera torch while
  // ringing. Loaded from prefs; _flashOn ping-pongs the current phase.
  bool _flashOn = false;
  Timer? _flashTimer;
  // Snoozed/dismissed: render a blank surface while the OS takes us off screen.
  bool _done = false;
  // The reminder's checklist items, from the same getById as notes/soundKey.
  // Display-only at ring time; check-off is the ephemeral _checked set below.
  List<String> _checklist = const [];
  // Which items the user has ticked this ring only — never persisted. A new
  // occurrence (or a re-ring after snooze) starts fresh, unticked.
  final _checked = <int>{};
  // Non-null once Dismiss is tapped on a challenge reminder: the problem the
  // user must solve. Snooze is never gated by this.
  Challenge? _pending;
  final _answer = TextEditingController();
  // Quick-snooze chip durations, loaded from prefs in initState. The fallback
  // is the initial value so chips render correctly for the microtask window
  // before prefs resolve — same fail-safe idiom as _challenge.
  List<int> _presets = const [5, 10, 30];

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    // Take over the ringing: cancel the notification (whose sound Android
    // stops as soon as the shade is opened) and loop the alarm sound
    // ourselves until Snooze/Dismiss is pressed.
    final p = parsePayload(widget.payload);
    // Honest "it rang and I saw it" marker — the ring UI is actually on screen.
    ref.read(databaseProvider).logFired(p.reminderId, p.title, 'fired');
    ref.read(notificationServiceProvider).cancel(p.id);
    // The OS notification may post a beat after we open (foreground-watcher
    // race) — cancel again once it has had time to appear. Guard `mounted`:
    // Snooze/Dismiss can unmount us inside this 2s window, and reading `ref`
    // after dispose throws.
    Timer(const Duration(seconds: 2), () {
      if (mounted) ref.read(notificationServiceProvider).cancel(p.id);
    });
    // Ring-screen-only lookup: rings with the reminder's chosen soundKey and
    // reads its dismiss challenge in one fetch. A deleted/missing reminder →
    // sound null (default alarm) and _challenge null → no gate (fail open
    // toward being able to dismiss, never toward trapping).
    ref.read(reminderRepositoryProvider).getById(p.reminderId).then((r) {
      // ponytail: same row, same await, same invoke — free. `stopAlarm` already
      // fires in `dispose` and now also cancels the vibrator natively; nothing
      // to add on the Dart side. Null vibeKey → the native Default buzz.
      _native.invokeMethod('playAlarm', {'sound': r?.soundKey, 'vibe': r?.vibeKey});
      // ponytail: same row, same await, same setState — reading `r?.notes` here
      // is free. A second getById would be a redundant read and would violate
      // the "one read path" instruction.
      if (mounted) {
        setState(() {
          _challenge = r?.challenge;
          _notes = r?.notes;
          _checklist = checklistItems(r?.checklist);
        });
      }
    });
    // Optionally say the title once, ~1.2s in — inside plan 14's <3s
    // RAMP_START window (alarm at its quietest) and after the TTS engine has
    // had time to initialize. Blank title → nothing to say.
    final title = p.title.trim();
    if (title.isNotEmpty) {
      SharedPreferences.getInstance().then((prefs) {
        if (!(prefs.getBool('speakTitle') ?? false) || !mounted) return;
        _speak = Timer(const Duration(milliseconds: 1200), () {
          if (mounted) _tts.speak(title);
        });
      });
    }
    // ponytail: separate tiny load rather than folding into the speakTitle
    // block (which is gated on a non-empty title) — getInstance is cached, so
    // the second call is free and the presets always load.
    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      int p(String k, int d) => (prefs.getInt(k) ?? d).clamp(1, 720);
      setState(() => _presets =
          [p('snoozePreset1', 5), p('snoozePreset2', 10), p('snoozePreset3', 30)]);
      if (prefs.getBool('flashOnRing') ?? false) {
        // ~0.7Hz: a calm pulse, well under the 3Hz photosensitivity ceiling.
        _flashTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
          if (!mounted) return;
          setState(() => _flashOn = !_flashOn);
          // Best-effort torch on the same beat; native swallows "no flash unit".
          _native.invokeMethod('setTorch', {'on': _flashOn});
        });
      }
      // ponytail: 700ms is THE calibration knob for this feature — the pulse
      // period. Its floor is set by accessibility, not taste: WCAG limits
      // flashing to <3 per second (photosensitive-seizure safety), so never
      // drop this below ~350ms. Slower = calmer; faster = more attention but
      // riskier. One timer, one bool, drives screen + torch together — no
      // second clock to keep aligned.
    });
  }

  @override
  void dispose() {
    _native.invokeMethod('stopAlarm');
    _flashTimer?.cancel();
    _native.invokeMethod('setTorch', {'on': false}); // never leave the LED lit
    // ponytail: dispose always runs on Snooze/Dismiss/back, and it already
    // calls stopAlarm — one more channel call here guarantees the torch is off.
    // A stuck-on torch is the one real bug in this feature (heat + battery), so
    // it gets an explicit off here AND a belt-and-suspenders off natively. If
    // the OS kills the process mid-ring the camera resource is released by the
    // system anyway, so process death needs no handling.
    _speak?.cancel();
    _tts.stop();
    _tick.cancel();
    _answer.dispose();
    super.dispose();
  }

  Future<void> _dismiss() async {
    final p = parsePayload(widget.payload);
    _speak?.cancel();
    _tts.stop();
    await _native.invokeMethod('stopAlarm');
    // Persist the dismissal (stops a nagging reminder's remaining re-rings)
    // and re-arm the rolling window (architecture: re-arm on alarm fire). A
    // failure must never strand the user on the ringing screen — leave
    // regardless.
    try {
      await ref.read(reminderRepositoryProvider).dismiss(p.reminderId);
    } finally {
      await _leave();
    }
  }

  /// Closes the ring screen onto whatever it covered (lock screen / other app).
  /// Only an alarm that rang while the user was inside Takna lands on home.
  Future<void> _leave() async {
    if (!mounted) return;
    // No frames are drawn once backgrounded, so dispose may not run until the
    // next open — silence the timers (torch blink included) here.
    _tick.cancel();
    _flashTimer?.cancel();
    setState(() => _done = true);
    try {
      _native.invokeMethod('setTorch', {'on': false}).ignore();
      await _native.invokeMethod<bool>('leaveAlarm');
    } catch (_) {
      // No native support (iOS) — fall through to home.
    }
    // The next open starts on home, not on a stale ring screen.
    if (mounted) context.go('/');
  }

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
  // ponytail: `_challenge!` is non-null here — `_pending` is only ever set in
  // the Dismiss gate, which requires `_challenge` == 'math'/'typed'.
  // Case-insensitive typed compare so a groggy caps-lock still passes.

  Future<void> _snooze(int minutes) async {
    final p = parsePayload(widget.payload);
    _speak?.cancel();
    _tts.stop();
    await _native.invokeMethod('stopAlarm');
    await ref.read(reminderRepositoryProvider).snooze(p.reminderId, minutes);
    await _leave();
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return const Scaffold(backgroundColor: Color(0xFF173B44));
    final p = parsePayload(widget.payload);
    final now = DateTime.now();
    const heroInk = Color(0xFFF2EBDA);
    const heroSub = Color(0xB3F2EBDA);
    const amber = Color(0xFFE0A43B);
    return Scaffold(
      backgroundColor: const Color(0xFF173B44),
      // Scroll when cramped (short screen, or the challenge input's keyboard is
      // up) so the answer field can never be clipped/occluded — the Spacers
      // still centre the content when there's room.
      body: Stack(children: [
      SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: Padding(
                  padding: const EdgeInsets.all(26),
                  child: Column(children: [
                    const Spacer(),
            // pulsing bell
            _Pulse(
              child: Container(
                width: 96,
                height: 96,
                decoration: const BoxDecoration(
                  color: Color(0x29E0A43B),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.notifications_active, size: 44, color: amber),
              ),
            ),
            const SizedBox(height: 36),
            Text('REMINDER', style: body(11, FontWeight.w700, amber, spacing: 2)),
            const SizedBox(height: 12),
            Text(p.title,
                textAlign: TextAlign.center,
                style: body(28, FontWeight.w800, heroInk, height: 1.2)),
            // ponytail: no 'NOTES' label — the amber `REMINDER` eyebrow already
            // frames this column; a second label is noise. Text-only, like the
            // notification body. maxLines 4 is a display clamp, not truncation
            // of stored data — the detail screen still shows the note in full.
            if (_notes != null && _notes!.trim().isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(_notes!.trim(),
                  textAlign: TextAlign.center,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: body(15, FontWeight.w400, heroSub, height: 1.4)),
            ],
            // ponytail: check-off is ephemeral — a local Set that dies with the
            // screen, NOT a per-occurrence store. A recurring "take meds"
            // checklist *should* start unticked every fire, so persisting adds a
            // column/occurrence-key and cross-isolate write for zero benefit.
            // Ceiling: if a user genuinely needs ticks to survive snooze/dismiss
            // within one occurrence, add a per-fire store then.
            if (_checklist.isNotEmpty) ...[
              const SizedBox(height: 14),
              for (var i = 0; i < _checklist.length; i++)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() =>
                      _checked.contains(i) ? _checked.remove(i) : _checked.add(i)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(
                          _checked.contains(i)
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                          size: 18, color: heroSub),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(_checklist[i],
                            textAlign: TextAlign.center,
                            style: body(15, FontWeight.w400, heroSub, height: 1.3).copyWith(
                                decoration: _checked.contains(i)
                                    ? TextDecoration.lineThrough
                                    : null)),
                      ),
                    ]),
                  ),
                ),
            ],
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(DateFormat('h:mm').format(now),
                    style: display(64, FontWeight.w700, Colors.white, spacing: -2)),
                const SizedBox(width: 8),
                Text(DateFormat('a').format(now),
                    style: display(22, FontWeight.w600, heroSub)),
              ],
            ),
            const Spacer(),
            // Quick presets: snooze by a chosen duration this once, without
            // touching the reminder's saved default (that's the big button).
            Row(children: [
              for (final m in _presets) ...[
                Expanded(
                  child: GestureDetector(
                    onTap: () => _snooze(m),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        color: const Color(0x29F2EBDA),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      alignment: Alignment.center,
                      child: Text('$m min',
                          style: body(13, FontWeight.w700, heroInk)),
                    ),
                  ),
                ),
                if (m != _presets.last) const SizedBox(width: 10),
              ],
            ]),
            const SizedBox(height: 12),
            // Dismiss challenge (math or typed phrase): shown only after
            // Dismiss is tapped on a challenge reminder. Sits above the
            // Dismiss button; the whole
            // Snooze row above stays active and ungated the entire time.
            if (_pending != null) ...[
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0x29F2EBDA),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(children: [
                  Text(_pending!.prompt,
                      key: const Key('challengePrompt'),
                      textAlign: TextAlign.center,
                      style: body(20, FontWeight.w700, heroInk)),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _answer,
                    keyboardType: _pending!.numeric
                        ? TextInputType.number
                        : TextInputType.text,
                    autocorrect: _pending!.numeric ? true : false,
                    enableSuggestions: _pending!.numeric ? true : false,
                    autofocus: true,
                    textAlign: TextAlign.center,
                    style: body(18, FontWeight.w700, heroInk),
                    decoration: InputDecoration(
                      hintText: _pending!.numeric ? 'Answer' : 'Type the phrase',
                      hintStyle: body(15, FontWeight.w500, heroSub),
                      filled: true,
                      fillColor: const Color(0x1AF2EBDA),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none),
                    ),
                  ),
                  const SizedBox(height: 12),
                  GestureDetector(
                    onTap: _checkAnswer,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: amber,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      alignment: Alignment.center,
                      child: Text('Check',
                          style: body(15, FontWeight.w700, const Color(0xFF173B44))),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 12),
            ],
            Row(children: [
              Expanded(
                child: GestureDetector(
                  onTap: () => _snooze(p.snoozeMinutes),
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: const Color(0x29F2EBDA),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    alignment: Alignment.center,
                    child: Text('Snooze ${p.snoozeMinutes} min',
                        style: body(15, FontWeight.w700, heroInk)),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GestureDetector(
                  onTap: () {
                    // No/unknown challenge → dismiss immediately (fail open,
                    // never trap). Otherwise reveal the challenge; the actual
                    // dismissal only runs on a correct answer (_checkAnswer →
                    // _dismiss).
                    if (_challenge != 'math' && _challenge != 'typed') {
                      _dismiss();
                      return;
                    }
                    setState(() => _pending = generateChallenge(
                        _challenge!, DateTime.now().microsecondsSinceEpoch));
                  },
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: amber,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: const [
                        BoxShadow(
                            color: Color(0x80E0A43B),
                            blurRadius: 24,
                            offset: Offset(0, 10),
                            spreadRadius: -6)
                      ],
                    ),
                    alignment: Alignment.center,
                    child: Text('Dismiss',
                        style: body(15, FontWeight.w700, const Color(0xFF173B44))),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 10),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
      // ponytail: overlay, not a background swap. Flashing the whole surface
      // bright would wash out the light-colored title/buttons every
      // half-second (an accessibility own-goal — unreadable at the peak). A
      // ≤50% amber wash *over* the content keeps text readable while the
      // *change* is what grabs the eye. `IgnorePointer` so it never eats a
      // Snooze/Dismiss tap. Gated on `_flashTimer != null` so when the feature
      // is off there is literally no extra widget — identical tree to today.
      if (_flashTimer != null)
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: _flashOn ? 0.5 : 0.0,
              duration: const Duration(milliseconds: 320),
              child: const ColoredBox(color: Color(0x80E0A43B)),
            ),
          ),
        ),
      ]),
    );
  }
}

class _Pulse extends StatefulWidget {
  const _Pulse({required this.child});
  final Widget child;
  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScaleTransition(
        scale: Tween(begin: .92, end: 1.08)
            .animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
        child: widget.child,
      );
}
