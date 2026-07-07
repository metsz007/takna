import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart'; // StateProvider (riverpod 3 legacy)
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../../../../core/database/database.dart';
import '../../../../core/theme/theme.dart';
import '../../../../core/theme/widgets.dart';
import '../../domain/recurrence.dart';
import '../providers.dart';
import '../widgets/missed_alarm_banner.dart';
import '../widgets/reliability_banner.dart';

/// Distinct non-null tags in use, sorted for a stable chip order. Derived in
/// memory from the watched list — never stored (CLAUDE.md: no derived data).
List<String> distinctTags(List<Reminder> rs) =>
    (rs.map((r) => r.tag).whereType<String>().toSet().toList()..sort());

/// Orders the home list per the chosen [HomeSort]. Reuses the caller's
/// already-computed [nextAt] map (no re-expansion). Pure/top-level so it's
/// testable without a widget, like `distinctTags`.
List<Reminder> sortedForHome(List<Reminder> rs, HomeSort sort,
    Map<String, ({DateTime at, bool snoozed})?> nextAt) {
  int cmp(Reminder a, Reminder b) {
    final p = switch (sort) {
      HomeSort.alphabetical =>
        a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      HomeSort.recentlyAdded => b.createdAt.compareTo(a.createdAt), // newest first
      HomeSort.nextFire => () {
          final at = nextAt[a.id]?.at, bt = nextAt[b.id]?.at;
          if (at == null && bt == null) return 0;
          if (at == null) return 1; // no-upcoming sinks to the bottom
          if (bt == null) return -1;
          return at.compareTo(bt);
        }(),
    };
    return p != 0 ? p : a.id.compareTo(b.id); // deterministic tiebreak
  }
  return [...rs]..sort(cmp);
}
// ponytail: `List.sort` isn't stable, so equal titles / equal fire times /
// same-ms `createdAt` (imports) would jitter between rebuilds — the id
// tiebreak makes every ordering deterministic for one extra `compareTo`. No
// separate stable-sort import.

/// Transient home filter: null = "All". Not persisted — reopening shows All.
final tagFilterProvider = StateProvider<String?>((ref) => null);

/// Transient home search text ('' = inactive). Not persisted — same as
/// tagFilterProvider; reopening shows an empty box.
final searchQueryProvider = StateProvider<String>((ref) => '');

/// Transient home selection: ids of reminders picked in multi-select mode.
/// Empty = normal mode (no separate bool). Not persisted — same as
/// tagFilterProvider. Assign a NEW set to trigger a rebuild (mutating in
/// place won't notify).
final homeSelectionProvider = StateProvider<Set<String>>((ref) => {});
// ponytail: empty-set == "not in selection mode" — deselecting the last row
// just empties the set and the bar/checkmarks vanish. A separate `bool
// selecting` would let you sit in an empty selection mode; nobody asked for
// that, and it's the standard Android behavior to exit at zero.

/// Case-insensitive substring match over a reminder's title and notes.
/// A blank query matches everything (search inactive). Pure/top-level so it's
/// unit-testable without a widget, same seam as distinctTags.
bool matchesQuery(Reminder r, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return r.title.toLowerCase().contains(q) ||
      (r.notes?.toLowerCase().contains(q) ?? false);
}
// ponytail: plain `contains` over two fields is the whole feature — no FTS,
// no drift query, no tokenizer, no fuzzy/typo matching. Upgrade path: if the
// list ever gets big enough that in-memory scan lags (thousands of rows,
// which this local app will never hit), move to a drift `LIKE` query.

/// A quick timer is a one-shot reminder that fires in [minutes] minutes. Built
/// exactly like the add screen's create branch (offset 0 — fire at the target,
/// not before; Alarm style — the app-wide create default), then handed to the
/// unchanged `save` path. Pure/top-level like `distinctTags` so it's testable
/// without a widget.
Reminder quickTimerReminder(int minutes,
    {int snoozeMinutes = 5, DateTime? now}) {
  final n = now ?? DateTime.now();
  return Reminder(
    id: const Uuid().v4(),
    title: '$minutes min timer',
    startDateTime: n.add(Duration(minutes: minutes)),
    timeZone: tz.local.name,
    rruleString: null,
    offsetMinutes: 0,
    snoozeMinutes: snoozeMinutes,
    isEnabled: true,
    isAlarm: true,
    nagMinutes: 0,
    isTemplate: false,
    createdAt: n,
    updatedAt: n,
  );
}

/// Preset quick-timer durations (minutes). Edit the list to change the chips;
/// not user-configurable (YAGNI until asked).
const _durations = [10, 20, 60];

/// Reminder count at which the home search box earns its space (mirrors the
/// `if (tags.isNotEmpty)` conditional-affordance pattern).
const _searchMin = 6;

String _countdown(DateTime d) {
  final diff = d.difference(DateTime.now());
  if (diff.isNegative) return 'now';
  final mins = diff.inMinutes;
  if (mins < 60) return 'in ${mins}m';
  final h = mins ~/ 60, m = mins % 60;
  return m > 0 ? 'in ${h}h ${m}m' : 'in ${h}h';
}

String _dayLabel(DateTime d) {
  final now = DateTime.now();
  if (DateUtils.isSameDay(d, now)) return 'Today';
  if (DateUtils.isSameDay(d, now.add(const Duration(days: 1)))) return 'Tomorrow';
  return DateFormat(d.year == now.year ? 'EEE, MMM d' : 'EEE, MMM d, y').format(d);
}

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    final reminders = ref.watch(remindersStreamProvider);
    final selecting = ref.watch(homeSelectionProvider).isNotEmpty;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          const _SelectionBar(), // shrinks to nothing when empty
          Expanded(
            child: reminders.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(
                child: Text('Something went wrong loading your reminders',
                    style: body(14, FontWeight.w600, t.ink2))),
              data: (list) =>
                  list.isEmpty ? const _EmptyState() : _HomeList(list),
            ),
          ),
        ]),
      ),
      // ponytail: the FAB is "add a reminder" — meaningless mid-selection, so
      // it's gated off rather than left to float uselessly over the bar.
      floatingActionButton: selecting
          ? null
          : Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GestureDetector(
                onTap: () => context.push('/add'),
                child: Container(
                  width: 60,
                  height: 60,
                  decoration: BoxDecoration(
                    color: t.accent,
                    shape: BoxShape.circle,
                    boxShadow: const [
                      BoxShadow(color: Color(0x99E0A43B), blurRadius: 26, offset: Offset(0, 14), spreadRadius: -6)
                    ],
                  ),
                  child: const Icon(Icons.add, color: Color(0xFF173B44), size: 28),
                ),
              ),
            ),
    );
  }
}

/// Shared bottom tab bar (Reminders / Settings).
class TkTabBar extends StatelessWidget {
  const TkTabBar({super.key, required this.current});
  final int current;

  @override
  Widget build(BuildContext context) {
    final t = context.tk;
    Widget tab(int i, IconData icon, String label, String route) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => i == current ? null : context.go(route),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 24, color: i == current ? t.accent : t.ink3),
            const SizedBox(height: 5),
            Text(label, style: body(10, FontWeight.w700, i == current ? t.ink : t.ink3)),
          ]),
        );
    return Container(
      decoration: BoxDecoration(color: t.navBg, border: Border(top: BorderSide(color: t.navLine))),
      child: SafeArea(
        top: false,
        child: Container(
          height: 68,
          padding: const EdgeInsets.only(top: 12),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            tab(0, Icons.schedule, 'Reminders', '/'),
            tab(1, Icons.tune, 'Settings', '/settings'),
          ]),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();
  @override
  Widget build(BuildContext context) {
    final t = context.tk;
    final h = DateTime.now().hour;
    final greeting = h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(DateFormat('EEEE, MMM d').format(DateTime.now()),
            style: body(12.5, FontWeight.w600, t.ink2)),
        const SizedBox(height: 3),
        Text(greeting, style: body(25, FontWeight.w800, t.ink, height: 1.1)),
      ]),
    );
  }
}

class _HomeList extends ConsumerWidget {
  const _HomeList(this.allReminders);
  final List<Reminder> allReminders;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    final now = DateTime.now();
    final reliable = ref.watch(reliabilityProvider).value?.reliable ?? true;
    // Templates are a hidden pool of copy-sources — never hero/section/tag/row.
    final reminders = [for (final r in allReminders) if (!r.isTemplate) r];
    final tags = distinctTags(reminders);
    final raw = ref.watch(tagFilterProvider);
    final sel = tags.contains(raw) ? raw : null; // clamp stale selection → All
    final query = ref.watch(searchQueryProvider);
    final visible = [
      for (final r in reminders)
        if ((sel == null || r.tag == sel) && matchesQuery(r, query)) r
    ];
    // ponytail: composing tag + search is just `&&` in the existing comprehension
    // — AND of two predicates, order-independent. No separate second pass.
    ({Reminder r, DateTime at, bool snoozed})? hero;
    final nextAt = <String, ({DateTime at, bool snoozed})?>{};
    for (final r in visible) {
      final next = effectiveNextFire(r, now);
      nextAt[r.id] = next;
      if (r.isEnabled && next != null && (hero == null || next.at.isBefore(hero.at))) {
        hero = (r: r, at: next.at, snoozed: next.snoozed);
      }
    }
    // ponytail: sort only reorders rows *within* the Today/Upcoming grouping;
    // the grouping (by next-fire day) and the hero pick are unchanged. One
    // comparator, one insertion point.
    final sorted = sortedForHome(visible, ref.watch(homeSortProvider), nextAt);
    final today = <Reminder>[];
    final upcoming = <Reminder>[];
    for (final r in sorted) {
      final at = nextAt[r.id]?.at;
      (at != null && DateUtils.isSameDay(at, now) ? today : upcoming).add(r);
    }

    Widget section(String title, List<Reminder> items) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 11),
              child: Row(children: [
                Expanded(child: Text(title, style: body(13, FontWeight.w700, t.ink))),
                Text('${items.length}', style: body(12, FontWeight.w600, t.ink3)),
              ]),
            ),
            ...items.map((r) => Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 11),
                  child: _ReminderRow(r, nextAt[r.id]),
                )),
          ],
        );

    final showSearch = reminders.length >= _searchMin || query.trim().isNotEmpty;

    return ListView(
      padding: const EdgeInsets.only(bottom: 110),
      children: [
        const _Header(),
        const _QuickTimers(),
        const _PauseBanner(),
        if (showSearch) const _SearchField(),
        if (tags.isNotEmpty) _TagChips(tags: tags, selected: sel),
        if (!reliable)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: ReliabilityBanner(),
          ),
        const MissedAlarmBanner(), // self-shrinks when no misses / while paused
        // ponytail: placed with the other attention banners above the hero. It's
        // global like reliability/pause — it ignores the tag filter (a miss on a
        // filtered-out tag is still a miss worth surfacing).
        if (hero != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: _HeroCard(hero.r, hero.at, hero.snoozed, reliable),
          ),
        if (today.isNotEmpty) section('Today', today),
        if (upcoming.isNotEmpty) section('Upcoming', upcoming),
        if (visible.isEmpty && query.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
            child: Center(
              child: Text('No reminders match "${query.trim()}"',
                  textAlign: TextAlign.center,
                  style: body(13.5, FontWeight.w500, t.ink2)),
            ),
          ),
        // ponytail: `_searchMin = 6` mirrors `if (tags.isNotEmpty)` — an affordance
        // that only appears once it earns its space. `|| query.isNotEmpty` keeps the
        // field on screen if a delete drops the count under the gate mid-search.
        // The empty-result hint prevents a blank screen (a tag filter can't hit this
        // — stale tags clamp to All — so it's the search's own empty case).
      ],
    );
  }
}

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
  void dispose() {
    _c.dispose();
    super.dispose();
  }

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
// ponytail: ConsumerStatefulWidget (not the stateless ConsumerWidget the
// chips use) only because the clear button needs a controller to reset the
// field text. The clear "x" is a standard, expected search affordance — not
// over-build.

/// Horizontally scrollable filter chips: "All" plus one per distinct tag.
/// ponytail: inline chips styled locally (like the weekday circles in add/edit),
/// not a new TkChip widget — one caller doesn't earn an abstraction.
class _TagChips extends ConsumerWidget {
  const _TagChips({required this.tags, required this.selected});
  final List<String> tags;
  final String? selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    Widget chip(String label, bool active, String? value) => GestureDetector(
          onTap: () => ref.read(tagFilterProvider.notifier).state = value,
          child: Container(
            margin: const EdgeInsets.only(right: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: active ? t.accent : t.field,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: active ? t.accent : t.line),
            ),
            child: Text(label,
                style: body(13, FontWeight.w600, active ? t.onAccent : t.ink2)),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 0, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          chip('All', selected == null, null),
          for (final tag in tags) chip(tag, tag == selected, tag),
        ]),
      ),
    );
  }
}

/// Tap-to-set quick timer chips. Each tap builds a one-shot reminder via
/// `quickTimerReminder` and saves it through the unchanged repository → the
/// timer streams into Today (and the hero if soonest) with no manual refresh.
/// ponytail: inline chips reusing the `_TagChips` look, not a new TkChip widget.
class _QuickTimers extends ConsumerWidget {
  const _QuickTimers();

  Future<void> _set(BuildContext context, WidgetRef ref, int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    final snooze = prefs.getInt('defaultSnooze') ?? 5;
    final r = quickTimerReminder(minutes, snoozeMinutes: snooze);
    await ref.read(reminderRepositoryProvider).save(r);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content:
            Text('Timer set for ${DateFormat('h:mm a').format(r.startDateTime)}'),
      ));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 0, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          Icon(Icons.timer_outlined, size: 16, color: t.ink2),
          const SizedBox(width: 6),
          Text('Timer', style: body(13, FontWeight.w600, t.ink2)),
          const SizedBox(width: 10),
          for (final m in _durations)
            GestureDetector(
              onTap: () => _set(context, ref, m),
              child: Container(
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: t.field,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: t.line),
                ),
                child: Text('$m min',
                    style: body(13, FontWeight.w600, t.ink2)),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Unmissable "all alarms paused" banner. A silent pause is the worst bug in
/// this app's terms, so this is loud (accent-filled) with an inline Resume.
/// Renders nothing when not paused; a stale past pausedUntil counts as not
/// paused.
class _PauseBanner extends ConsumerWidget {
  const _PauseBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    final raw = ref.watch(pausedUntilProvider).value;
    if (raw == null || !raw.isAfter(DateTime.now())) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(15, 14, 12, 14),
        decoration:
            BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          const Icon(Icons.pause_circle_filled, size: 20, color: Color(0xFF173B44)),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
                'All alarms paused until ${DateFormat('MMM d, y').format(raw)}',
                style: body(13, FontWeight.w700, const Color(0xFF173B44), height: 1.35)),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () async {
              await ref.read(reminderRepositoryProvider).setPausedUntil(null);
              ref.invalidate(pausedUntilProvider);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
              decoration: BoxDecoration(
                  color: const Color(0xFF173B44),
                  borderRadius: BorderRadius.circular(20)),
              child: Text('Resume', style: body(12, FontWeight.w700, Colors.white)),
            ),
          ),
        ]),
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard(this.reminder, this.at, this.snoozed, this.reliable);
  final Reminder reminder;
  final DateTime at;
  final bool snoozed;
  final bool reliable;

  @override
  Widget build(BuildContext context) {
    final t = context.tk;
    final time = DateFormat('h:mm').format(at);
    final suffix = DateFormat('a').format(at);
    return GestureDetector(
      onTap: () => context.push('/detail/${reminder.id}'),
      child: TkHero(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
                child: Text(snoozed ? 'SNOOZED' : 'NEXT REMINDER',
                    style: body(10, FontWeight.w700, t.accent, spacing: 1.5))),
            TkBadge(snoozed ? 'Snoozed' : recurrenceLabel(reminder.rruleString),
                filled: true),
          ]),
          const SizedBox(height: 13),
          Text(reminder.title, style: body(19, FontWeight.w700, t.heroInk)),
          const SizedBox(height: 5),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(time, style: display(42, FontWeight.w700, Colors.white, spacing: -1)),
                    const SizedBox(width: 5),
                    Text(suffix, style: display(15, FontWeight.w600, t.heroSub)),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration:
                    BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(20)),
                child: Text(_countdown(at),
                    style: body(12, FontWeight.w700, const Color(0xFF173B44))),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(children: [
            reliable
                ? Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: t.accent,
                      shape: BoxShape.circle,
                      boxShadow: const [BoxShadow(color: Color(0x38E0A43B), spreadRadius: 3)],
                    ),
                  )
                : Icon(Icons.warning_amber_rounded, size: 13, color: t.accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  !reliable
                      ? 'Alarm set · may not ring until you fix permissions'
                      : reminder.isAlarm
                          ? 'Alarm set · notifies even when your phone is locked'
                          : 'Notification set · sounds once at the scheduled time',
                  style: body(11, FontWeight.w500, t.heroSub)),
            ),
          ]),
        ]),
      ),
    );
  }
}

class _ReminderRow extends ConsumerWidget {
  const _ReminderRow(this.reminder, this.next);
  final Reminder reminder;
  final ({DateTime at, bool snoozed})? next;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    final at = next?.at;
    final snoozed = next?.snoozed ?? false;
    final when = at == null
        ? 'No upcoming'
        : DateUtils.isSameDay(at, DateTime.now())
            ? DateFormat('h:mm a').format(at)
            : '${_dayLabel(at)} · ${DateFormat('h:mm a').format(at)}';
    final selection = ref.watch(homeSelectionProvider);
    final selecting = selection.isNotEmpty;
    final selected = selection.contains(reminder.id);
    // ponytail: assign a fresh {...set} — StateProvider only notifies on a new
    // reference. In-place add/remove is the classic riverpod no-rebuild trap.
    void toggleSel() {
      final next = {...selection};
      if (selected) {
        next.remove(reminder.id);
      } else {
        next.add(reminder.id);
      }
      ref.read(homeSelectionProvider.notifier).state = next;
    }

    return TkCard(
      onTap: selecting ? toggleSel : () => context.push('/detail/${reminder.id}'),
      // long-press enters mode by selecting this row; once in mode, tap is enough.
      onLongPress: selecting ? null : toggleSel,
      padding: const EdgeInsets.fromLTRB(13, 12, 13, 12),
      child: Row(children: [
        if (selected)
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
                color: t.accent, borderRadius: BorderRadius.circular(38 * .32)),
            child: Icon(Icons.check, size: 38 * .52, color: t.onAccent),
          )
        else
          TkIconBox(icon: snoozed ? Icons.snooze : Icons.notifications_outlined),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(reminder.title,
                style: body(14, FontWeight.w600, t.ink), overflow: TextOverflow.ellipsis),
            const SizedBox(height: 3),
            Row(children: [
              Flexible(child: Text(when, style: display(12, FontWeight.w600, t.ink2))),
              const SizedBox(width: 7),
              if (snoozed) ...[
                const TkBadge('Snoozed', filled: true),
                const SizedBox(width: 5),
              ],
              TkBadge(recurrenceLabel(reminder.rruleString)),
            ]),
          ]),
        ),
        // A toggle competing with row-selection taps is confusing — hide it
        // while selecting.
        if (!selecting) ...[
          const SizedBox(width: 8),
          TkToggle(
            value: reminder.isEnabled,
            onChanged: (v) => ref.read(reminderRepositoryProvider).setEnabled(reminder.id, v),
          ),
        ],
      ]),
    );
  }
}

/// Contextual multi-select bar pinned above the home list. Copies _PauseBanner:
/// a ConsumerWidget that shrinks to nothing when the selection is empty, else
/// renders the accent bar with a count and the two batch actions.
class _SelectionBar extends ConsumerWidget {
  const _SelectionBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.tk;
    final sel = ref.watch(homeSelectionProvider);
    if (sel.isEmpty) return const SizedBox.shrink(); // same as _PauseBanner
    final all = ref.watch(remindersStreamProvider).value ?? const [];
    final chosen = [for (final r in all) if (sel.contains(r.id)) r];
    final allEnabled = chosen.isNotEmpty && chosen.every((r) => r.isEnabled);
    // ponytail: `chosen` is derived from the live stream each build — selection
    // holds ids, so a deleted/edited row can't leave stale reminder objects here.

    void clear() => ref.read(homeSelectionProvider.notifier).state = {};

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
      child: Container(
        padding: const EdgeInsets.fromLTRB(9, 8, 12, 8),
        decoration:
            BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: clear,
            child: const Padding(
              padding: EdgeInsets.all(6),
              child: Icon(Icons.close, size: 20, color: Color(0xFF173B44)),
            ),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text('${sel.length} selected',
                style: body(14, FontWeight.w700, const Color(0xFF173B44))),
          ),
          // ponytail: Pause/Resume is ONE button, not two. Every selected
          // reminder enabled → "Pause" (disable all); any already off →
          // "Resume" (enable all). Per-row mixed toggling is what the row toggle
          // already does one at a time.
          _BarAction(
            icon: allEnabled ? Icons.pause : Icons.play_arrow,
            label: allEnabled ? 'Pause' : 'Resume',
            onTap: () async {
              await ref
                  .read(reminderRepositoryProvider)
                  .setEnabledMany(sel.toList(), !allEnabled);
              clear();
            },
          ),
          const SizedBox(width: 8),
          _BarAction(
            icon: Icons.delete_outline,
            label: 'Delete',
            onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: Text('Delete ${sel.length} reminders?'),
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
              if (ok == true) {
                await ref.read(reminderRepositoryProvider).deleteMany(sel.toList());
                clear();
              }
            },
          ),
        ]),
      ),
    );
  }
}

/// Inline pill action inside _SelectionBar (dark on the accent bar).
class _BarAction extends StatelessWidget {
  const _BarAction({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
            color: const Color(0xFF173B44), borderRadius: BorderRadius.circular(20)),
        child: Row(children: [
          Icon(icon, size: 15, color: Colors.white),
          const SizedBox(width: 5),
          Text(label, style: body(12, FontWeight.w700, Colors.white)),
        ]),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();
  @override
  Widget build(BuildContext context) {
    final t = context.tk;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const _Header(),
      Expanded(
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 104,
              height: 104,
              decoration:
                  BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
              child: Icon(Icons.schedule, size: 46, color: t.ic1),
            ),
            const SizedBox(height: 26),
            Text('No reminders yet', style: body(20, FontWeight.w700, t.ink)),
            const SizedBox(height: 9),
            SizedBox(
              width: 230,
              child: Text(
                'Add your first reminder and Takna will make sure it wakes you — on time, every time.',
                textAlign: TextAlign.center,
                style: body(13.5, FontWeight.w400, t.ink2, height: 1.55),
              ),
            ),
            const SizedBox(height: 24),
            GestureDetector(
              onTap: () => context.push('/add'),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 26, vertical: 14),
                decoration: BoxDecoration(
                  color: t.accent,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: const [
                    BoxShadow(
                        color: Color(0x99E0A43B),
                        blurRadius: 22,
                        offset: Offset(0, 10),
                        spreadRadius: -6)
                  ],
                ),
                child: Text('Add a reminder',
                    style: body(14, FontWeight.w700, t.onAccent)),
              ),
            ),
            const SizedBox(height: 20),
            const _QuickTimers(),
          ]),
        ),
      ),
    ]);
  }
}
