import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../../core/database/database.dart';
import '../../../../core/theme/theme.dart';
import '../../../../core/theme/widgets.dart';
import '../../domain/recurrence.dart';
import '../providers.dart';
import '../widgets/reliability_banner.dart';

class ReminderDetailScreen extends ConsumerWidget {
  const ReminderDetailScreen({super.key, required this.reminderId});
  final String reminderId;

  String _dayLabel(DateTime d) {
    final now = DateTime.now();
    if (DateUtils.isSameDay(d, now)) return 'Today';
    if (DateUtils.isSameDay(d, now.add(const Duration(days: 1)))) return 'Tomorrow';
    return DateFormat(d.year == now.year ? 'EEE, MMM d' : 'EEE, MMM d, y').format(d);
  }

  Widget _pill(BuildContext context, String label,
      {required bool filled, required VoidCallback onTap}) {
    final t = context.tk;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(left: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
            color: filled ? t.accentSoft : t.surface,
            border: filled ? null : Border.all(color: t.line),
            borderRadius: BorderRadius.circular(20)),
        child: Text(label,
            style:
                body(11.5, FontWeight.w700, filled ? t.accentInk : t.ink2)),
      ),
    );
  }

  /// Two native pickers (date then time), seeded on the occurrence, then move.
  Future<void> _pickMove(
      BuildContext context, WidgetRef ref, DateTime o) async {
    final d = await showDatePicker(
        context: context,
        initialDate: o,
        firstDate: DateTime.now(),
        lastDate: o.add(const Duration(days: 365)));
    if (d == null || !context.mounted) return;
    final tod = await showTimePicker(
        context: context, initialTime: TimeOfDay.fromDateTime(o));
    if (tod == null || !context.mounted) return;
    await ref.read(reminderRepositoryProvider).move(
        reminderId, o, DateTime(d.year, d.month, d.day, tod.hour, tod.minute));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    final reminder = ref.watch(reminderByIdProvider(reminderId));
    return Scaffold(
      body: SafeArea(
        child: reminder.when(
          // Keep showing current data while the provider reloads after a DB
          // write (skip/snooze/edit) — otherwise the whole page flashes a
          // spinner on every mutation.
          skipLoadingOnReload: true,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(
            child: Text("Couldn't load this reminder",
                style: body(14, FontWeight.w600, t.ink2))),
          data: (r) {
            if (r == null) return const Center(child: Text('Reminder not found'));
            // The list the app already streams (providers.dart:22) — home +
            // add/edit's pickers read the same one. reminderByIdProvider already
            // watches it, so this is not a new read path: no new provider, no DB
            // query, no repository call.
            final all =
                ref.watch(remindersStreamProvider).value ?? const <Reminder>[];
            // Forward: the reminder X arms on dismiss (null / self / deleted →
            // null → renders nothing, mirroring setDismissedUntil's guards,
            // database.dart:170-175).
            final chainTarget =
                (r.chainedReminderId == null || r.chainedReminderId == r.id)
                    ? null
                    : all.where((x) => x.id == r.chainedReminderId).firstOrNull;
            // Reverse: every watched reminder that arms THIS one on its dismiss.
            final armedBy = [for (final x in all) if (x.chainedReminderId == r.id) x];
            // ponytail: `.firstOrNull` (dart:collection extension) over a
            // try/catch or `.isEmpty ? null`. A stale id simply yields null —
            // same inert outcome as the DB's missing-target no-op, no cleanup
            // needed.
            final now = DateTime.now();
            final checklist = checklistItems(r.checklist);
            final next5 = upcomingWithSkips(r, now, 5);
            // Occurrence list below stays pure RRULE; the hero uses the
            // snooze-aware effective next fire.
            final next = effectiveNextFire(r, now);
            final snoozed = next?.snoozed ?? false;
            final nextFire = next?.at;
            return ListView(
              padding: const EdgeInsets.only(bottom: 40),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
                  child: Row(children: [
                    TkIconButton(icon: Icons.arrow_back_ios_new, onTap: () => context.pop()),
                    const Spacer(),
                    TkIconButton(
                      icon: Icons.control_point_duplicate,
                      onTap: () => context.push('/add?copy=$reminderId'),
                    ),
                    const SizedBox(width: 9),
                    TkIconButton(
                      icon: Icons.delete_outline,
                      onTap: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (d) => AlertDialog(
                            title: const Text('Delete reminder?'),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(d, false),
                                  child: const Text('Cancel')),
                              TextButton(
                                  onPressed: () => Navigator.pop(d, true),
                                  child: const Text('Delete')),
                            ],
                          ),
                        );
                        if (ok == true && context.mounted) {
                          await ref.read(reminderRepositoryProvider).delete(reminderId);
                          if (context.mounted) context.pop();
                        }
                      },
                    ),
                    const SizedBox(width: 9),
                    GestureDetector(
                      onTap: () => context.push('/edit/$reminderId'),
                      child: Container(
                        height: 38,
                        padding: const EdgeInsets.symmetric(horizontal: 15),
                        decoration: BoxDecoration(
                            color: t.accent, borderRadius: BorderRadius.circular(12)),
                        child: Row(children: [
                          const Icon(Icons.edit_outlined, size: 15, color: Color(0xFF173B44)),
                          const SizedBox(width: 7),
                          Text('Edit', style: body(13, FontWeight.w700, const Color(0xFF173B44))),
                        ]),
                      ),
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                            color: t.accentSoft, borderRadius: BorderRadius.circular(8)),
                        child: Text(recurrenceLabel(r.rruleString).toUpperCase(),
                            style: body(10, FontWeight.w600, t.accentInk, spacing: 1)),
                      ),
                      const SizedBox(width: 9),
                      Text(r.isEnabled ? 'Active' : 'Paused',
                          style: body(12, FontWeight.w500, r.isEnabled ? t.ok : t.ink3)),
                    ]),
                    const SizedBox(height: 14),
                    Text(r.title, style: body(27, FontWeight.w800, t.ink, height: 1.15)),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                  child: TkHero(
                    radius: 22,
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(snoozed ? 'SNOOZED' : 'NEXT ALARM',
                          style: body(10, FontWeight.w700, t.accent, spacing: 1.4)),
                      const SizedBox(height: 8),
                      nextFire == null
                          ? Text('No upcoming occurrences',
                              style: body(15, FontWeight.w700, t.heroInk))
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                Text(_dayLabel(nextFire),
                                    style: body(15, FontWeight.w700, t.heroInk)),
                                const SizedBox(width: 8),
                                Text(DateFormat('h:mm a').format(nextFire),
                                    style:
                                        display(30, FontWeight.w700, Colors.white, spacing: -.5)),
                              ],
                            ),
                    ]),
                  ),
                ),
                ...() {
                  final last = ref.watch(lastFiredProvider(reminderId)).asData?.value;
                  if (last == null) return const <Widget>[];
                  return [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                      child: Text(
                          'Last fired: ${_dayLabel(last.firedAt)} '
                          '${DateFormat('h:mm a').format(last.firedAt)} · ${last.kind}',
                          style: body(13, FontWeight.w500, t.ink3)),
                    ),
                  ];
                }(),
                if (r.notes != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                    child: TkCard(
                      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('NOTES', style: body(10, FontWeight.w600, t.ink3, spacing: 1)),
                        const SizedBox(height: 7),
                        Text(r.notes!, style: body(14, FontWeight.w400, t.ink, height: 1.55)),
                      ]),
                    ),
                  ),
                // ponytail: detail is a read-only preview — the icons are
                // static, no toggle. The check-off interaction lives only where
                // it's actionable (the ring).
                if (checklist.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                    child: TkCard(
                      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('CHECKLIST', style: body(10, FontWeight.w600, t.ink3, spacing: 1)),
                        const SizedBox(height: 10),
                        for (final item in checklist)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Icon(Icons.check_circle_outline, size: 17, color: t.ink3),
                              const SizedBox(width: 10),
                              Expanded(child: Text(item,
                                  style: body(14, FontWeight.w400, t.ink, height: 1.4))),
                            ]),
                          ),
                      ]),
                    ),
                  ),
                if (chainTarget != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                    child: TkCard(
                      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('WHEN DISMISSED', style: body(10, FontWeight.w600, t.ink3, spacing: 1)),
                        const SizedBox(height: 7),
                        Row(children: [
                          Icon(Icons.link, size: 16, color: t.ink3),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                                'Arms ${chainTarget.title} after '
                                '${r.chainDelayMinutes ?? 5} min',
                                style: body(14, FontWeight.w400, t.ink, height: 1.4)),
                          ),
                        ]),
                      ]),
                    ),
                  ),
                // ponytail: `r.chainDelayMinutes ?? 5` is the display twin of the
                // arming default (database.dart:176). Not re-applying the
                // `.clamp(1, 720)` — the picker only ever writes 5/10/15/30 (plan
                // 36 step 3), so a clamp here would guard input that can't occur.
                // Display-only: no tap, no navigation to Y.
                if (armedBy.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                    child: Text(
                        armedBy.length == 1
                            ? 'Armed by ${armedBy.first.title}'
                            : 'Armed by ${armedBy.first.title} and ${armedBy.length - 1} more',
                        style: body(13, FontWeight.w500, t.ink3)),
                  ),
                // ponytail: a plain muted line, not another TkCard — this is
                // provenance ("something else triggers me"), not config set on
                // this screen, so it reads like "Last fired" not like NOTES.
                // Multiple sources collapse to "X and N more"; a one-to-many
                // chain is rare and the full roster isn't worth the vertical
                // space.
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 24, 24, 10),
                  child: Row(children: [
                    Text('Next 5 occurrences', style: body(13, FontWeight.w700, t.ink)),
                    const SizedBox(width: 8),
                    Icon(Icons.check_circle_outline, size: 15, color: t.ok),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(children: [
                    for (var i = 0; i < next5.length; i++)
                      Container(
                        padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 4),
                        decoration:
                            BoxDecoration(border: Border(bottom: BorderSide(color: t.line))),
                        child: Row(children: [
                          // Skipped rows stay in place, faded, with inline Undo.
                          Expanded(
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 250),
                              opacity: next5[i].skipped ? 0.35 : 1,
                              child: Row(children: [
                                Container(
                                  width: 26,
                                  height: 26,
                                  decoration: BoxDecoration(
                                      color: t.accentSoft,
                                      borderRadius: BorderRadius.circular(8)),
                                  alignment: Alignment.center,
                                  child: Text('${i + 1}',
                                      style: display(11, FontWeight.w700, t.accentInk)),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                    child: Text(_dayLabel(next5[i].at),
                                        style: body(14, FontWeight.w600, t.ink))),
                                Text(DateFormat('h:mm a').format(next5[i].at),
                                    style: display(13, FontWeight.w600, t.ink2)),
                              ]),
                            ),
                          ),
                          if (r.rruleString != null)
                            ...() {
                              // A moved row: "Moved" chip + Undo (keyed on the
                              // original time). Otherwise the existing Skip/Undo
                              // plus a Move pill on a normal (unskipped) row.
                              final moved = next5[i].movedFrom;
                              if (moved != null) {
                                return [
                                  Container(
                                    margin: const EdgeInsets.only(left: 12),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(
                                        color: t.accentSoft,
                                        borderRadius: BorderRadius.circular(20)),
                                    child: Text('Moved',
                                        style: body(
                                            11.5, FontWeight.w700, t.accentInk)),
                                  ),
                                  _pill(context, 'Undo', filled: true,
                                      onTap: () => ref
                                          .read(reminderRepositoryProvider)
                                          .unmove(reminderId, moved)),
                                ];
                              }
                              if (next5[i].skipped) {
                                return [
                                  _pill(context, 'Undo', filled: true,
                                      onTap: () => ref
                                          .read(reminderRepositoryProvider)
                                          .unskip(reminderId, next5[i].at)),
                                ];
                              }
                              return [
                                _pill(context, 'Move', filled: false,
                                    onTap: () => _pickMove(context, ref, next5[i].at)),
                                _pill(context, 'Skip', filled: false,
                                    onTap: () => ref
                                        .read(reminderRepositoryProvider)
                                        .skip(reminderId, next5[i].at)),
                              ];
                            }(),
                        ]),
                      ),
                  ]),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 16, 20, 0),
                  child: ReliabilityBanner(showWhenReliable: true),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
