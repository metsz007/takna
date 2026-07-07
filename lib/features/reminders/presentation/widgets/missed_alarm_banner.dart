import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme/theme.dart';
import '../providers.dart';

/// Compact home nudge: enabled alarm-mode occurrences whose fire time passed
/// with no ring/snooze/dismiss recorded. Reuses alarmReportProvider wholesale
/// — derives and stores nothing. Soft "no ring recorded" wording matches the
/// HistoryScreen section it links to. Renders nothing when there are no
/// misses (the common case) or while a vacation pause is currently active.
class MissedAlarmBanner extends ConsumerWidget {
  const MissedAlarmBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    // Currently paused → the loud _PauseBanner already owns the screen; a
    // "you missed alarms" line beside it would contradict a deliberate pause.
    final paused = ref.watch(pausedUntilProvider).value;
    if (paused != null && paused.isAfter(DateTime.now())) {
      return const SizedBox.shrink();
    }
    // null while the report resolves → show nothing (no flash before we know).
    final n = ref.watch(alarmReportProvider).value?.missed.length ?? 0;
    if (n == 0) return const SizedBox.shrink();

    final label = n == 1
        ? '1 alarm had no ring recorded'
        : '$n alarms had no ring recorded';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => context.push('/history'),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
          decoration: BoxDecoration(
              color: t.accentSoft, borderRadius: BorderRadius.circular(14)),
          child: Row(children: [
            Icon(Icons.notifications_off_outlined, size: 18, color: t.accentInk),
            const SizedBox(width: 10),
            Expanded(
              child: Text('$label · tap to review',
                  style: body(12, FontWeight.w600, t.accentInk, height: 1.4)),
            ),
            Icon(Icons.chevron_right, size: 18, color: t.accentInk),
          ]),
        ),
      ),
    );
  }
}
// ponytail: count-only, no per-miss list on the banner — the /history screen
// it links to already itemizes them (history_screen.dart:82-91). One tap to
// the full detail beats duplicating rows + a third copy of `_dayLabel` here.
// ponytail: reuses `alarmReportProvider` untouched — the honest scoping
// (isAlarm/isEnabled/!isTemplate, snooze/dismiss = covered, skips excluded)
// lives in buildAlarmReport and is already tested; do NOT re-derive here.
