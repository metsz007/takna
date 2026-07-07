import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/database/database.dart';
import '../../../../core/theme/theme.dart';
import '../../../../core/theme/widgets.dart';
import '../../domain/recurrence.dart';
import '../providers.dart';

/// Lists template reminders (isTemplate) so the user can start a fresh reminder
/// from one (tap → /add?copy=) or edit/delete the template itself (edit icon →
/// /edit/). Reuses the shared remindersStreamProvider filtered the other way —
/// no new provider, no new save path.
class TemplatesScreen extends ConsumerWidget {
  const TemplatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    final reminders = ref.watch(remindersStreamProvider);
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
              child: Row(children: [
                TkIconButton(
                    icon: Icons.arrow_back_ios_new, onTap: () => context.pop()),
                const SizedBox(width: 14),
                Expanded(
                    child: Text('Templates',
                        style: body(22, FontWeight.w800, t.ink))),
                GestureDetector(
                  onTap: () => context.push('/add?template=1'),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                        color: t.accent, borderRadius: BorderRadius.circular(12)),
                    child: Text('New template',
                        style: body(13, FontWeight.w700, t.onAccent)),
                  ),
                ),
              ]),
            ),
            Expanded(
              child: reminders.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(
                    child: Text("Couldn't load templates",
                        style: body(14, FontWeight.w600, t.ink2))),
                data: (list) {
                  final templates = [for (final r in list) if (r.isTemplate) r];
                  if (templates.isEmpty) return const _Empty();
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 40),
                    children: [
                      for (final r in templates)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 11),
                          child: _TemplateRow(r),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One template: tap to start a new reminder from it; edit icon to change the
/// template itself (the edit screen preserves the flag and hosts Delete).
class _TemplateRow extends StatelessWidget {
  const _TemplateRow(this.reminder);
  final Reminder reminder;

  @override
  Widget build(BuildContext context) {
    final t = context.tk;
    return TkCard(
      onTap: () => context.push('/add?copy=${reminder.id}'),
      padding: const EdgeInsets.fromLTRB(13, 12, 13, 12),
      child: Row(children: [
        const TkIconBox(icon: Icons.dashboard_customize_outlined),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(reminder.title,
                style: body(14, FontWeight.w600, t.ink),
                overflow: TextOverflow.ellipsis),
            const SizedBox(height: 3),
            TkBadge(recurrenceLabel(reminder.rruleString)),
          ]),
        ),
        const SizedBox(width: 8),
        TkIconButton(
            icon: Icons.edit_outlined,
            onTap: () => context.push('/edit/${reminder.id}')),
      ]),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();
  @override
  Widget build(BuildContext context) {
    final t = context.tk;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 104,
            height: 104,
            decoration:
                BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
            child: Icon(Icons.dashboard_customize_outlined, size: 44, color: t.ic1),
          ),
          const SizedBox(height: 26),
          Text('No templates yet', style: body(20, FontWeight.w700, t.ink)),
          const SizedBox(height: 9),
          Text(
            'Save any reminder as a template to reuse its shape without it ringing.',
            textAlign: TextAlign.center,
            style: body(13.5, FontWeight.w400, t.ink2, height: 1.55),
          ),
        ]),
      ),
    );
  }
}
