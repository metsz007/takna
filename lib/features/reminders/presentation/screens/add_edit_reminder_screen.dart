import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../../../../core/database/database.dart';
import '../../../../core/notifications/sounds.dart';
import '../../../../core/notifications/vibrations.dart';
import '../../../../core/theme/theme.dart';
import '../../../../core/theme/widgets.dart';
import '../../domain/recurrence.dart';
import '../providers.dart';
import '../widgets/recurrence_sheet.dart';
// ponytail: importing one screen's pure helper into another beats copying the
// dedupe logic or hoisting it to a new util file for a second caller. If a
// third caller appears, move distinctTags to a shared domain/util file then.
import 'home_screen.dart' show distinctTags;

class AddEditReminderScreen extends ConsumerStatefulWidget {
  const AddEditReminderScreen(
      {super.key, this.reminderId, this.copyFromId, this.initialTemplate = false});
  final String? reminderId;
  // Seed the form from an existing reminder while staying in create mode (new
  // uuid, fresh timestamps, un-snoozed). Only used when reminderId is null.
  final String? copyFromId;
  // Pre-arm the "Save as template" toggle for /add?template=1. Only meaningful
  // in create mode with no copy source — _fillFrom overrides it in edit mode.
  final bool initialTemplate;

  @override
  ConsumerState<AddEditReminderScreen> createState() => _AddEditState();
}

class _AddEditState extends ConsumerState<AddEditReminderScreen> {
  final _title = TextEditingController();
  final _notes = TextEditingController();
  final _checklist = TextEditingController();
  final _tag = TextEditingController();
  DateTime _date = DateTime.now().add(const Duration(hours: 1));
  String? _rrule;
  // End condition, kept separate from the base _rrule so the sheet's preset
  // match and _toggleDay's BYDAY regex stay working; merged onto _rrule at save.
  DateTime? _until;
  int? _count;
  int _offset = 0;
  int _snooze = 5;
  bool _isAlarm = true;
  // null = off; 'math' = require solving a math problem before Dismiss works.
  String? _challenge;
  // null = System default; a catalog key (see sounds.dart) names a bundled tone.
  String? _soundKey;
  // null = Default buzz; a catalog key (see vibrations.dart) names a pattern.
  String? _vibeKey;
  // 0 = off; N = re-ring every N minutes after fire time until dismissed.
  int _nag = 0;
  // How many times to re-ring before giving up (see nag card picker: 2/4/8).
  // Default 8 = pre-plan behavior; only meaningful when _nag > 0.
  int _nagCount = 8;
  // 0 = off; N = a gentle heads-up notification N minutes before the fire.
  int _headsUp = 0;
  // Chaining: id of the reminder to arm on dismiss (null = off) and how many
  // minutes after dismiss to ring it.
  String? _chainedId;
  int _chainDelay = 5;
  // true = save as a reusable template (hidden from home, never fires).
  bool _isTemplate = false;
  bool _loaded = false;
  // Preserved across an edit so saving doesn't re-enable a paused reminder or
  // reset its creation date. Defaults hold for create mode.
  bool _isEnabled = true;
  DateTime? _createdAt;
  // Schedule as loaded, so _save can tell whether the user changed it — editing
  // the time/rrule of a paused (fired) reminder signals intent to re-enable.
  DateTime? _loadedDate;
  String? _loadedRrule;

  bool get isEdit => widget.reminderId != null;

  // Alarm-clock pattern: for daily/weekly repeats the date is meaningless —
  // only the time (and weekdays) matter. Date stays for once/monthly/yearly.
  bool get _isWeekly => _rrule?.contains('FREQ=WEEKLY') ?? false;
  bool get _isDaily => _rrule?.contains('FREQ=DAILY') ?? false;
  bool get _needsDate => !_isWeekly && !_isDaily;

  static const _weekdayCodes = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
  static const _weekdayLabels = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  Set<String> get _byday {
    final m = RegExp(r'BYDAY=([A-Z,]+)').firstMatch(_rrule ?? '');
    return m == null ? {} : m.group(1)!.split(',').toSet();
  }

  void _toggleDay(String code) {
    final days = _byday;
    if (days.contains(code)) {
      if (days.length == 1) return; // keep at least one day
      days.remove(code);
    } else {
      days.add(code);
    }
    final ordered = _weekdayCodes.where(days.contains).join(',');
    final without = _rrule!.replaceAll(RegExp(r';?BYDAY=[A-Z,]+'), '');
    setState(() => _rrule = '$without;BYDAY=$ordered');
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // The row to seed from: the edited reminder, or the copy source. Both go
    // through getById; only edit mode also carries over the identity fields.
    final sourceId = widget.reminderId ?? widget.copyFromId;
    if (sourceId != null) {
      final r = await ref.read(reminderRepositoryProvider).getById(sourceId);
      if (r != null) _fillFrom(r, asCopy: !isEdit);
    } else {
      _isTemplate = widget.initialTemplate;
      final prefs = await SharedPreferences.getInstance();
      _offset = prefs.getInt('defaultOffset') ?? 0;
      _snooze = prefs.getInt('defaultSnooze') ?? 5;
    }
    if (mounted) setState(() => _loaded = true);
  }

  /// Copies the editable fields from [r]. For an edit (`asCopy: false`) it also
  /// carries the identity fields (createdAt, isEnabled, loaded schedule) so the
  /// save updates in place; for a copy those stay at create-mode defaults so
  /// _save mints a fresh reminder — new uuid, fresh timestamps, un-snoozed.
  void _fillFrom(Reminder r, {required bool asCopy}) {
    _title.text = r.title;
    _notes.text = r.notes ?? '';
    _checklist.text = r.checklist ?? '';
    _tag.text = r.tag ?? '';
    _date = r.startDateTime;
    if (r.rruleString == null) {
      _rrule = null;
    } else {
      final parts = splitRrule(r.rruleString!);
      _rrule = parts.base;
      _until = parts.until;
      _count = parts.count;
    }
    _offset = r.offsetMinutes;
    _snooze = r.snoozeMinutes;
    _isAlarm = r.isAlarm;
    _challenge = r.challenge;
    _soundKey = r.soundKey;
    _vibeKey = r.vibeKey;
    _nag = r.nagMinutes;
    _nagCount = r.nagCount ?? 8;
    _headsUp = r.headsUpMinutes ?? 0;
    // asCopy carries the chain too — a duplicated routine step keeps its link.
    _chainedId = r.chainedReminderId;
    _chainDelay = r.chainDelayMinutes ?? 5;
    if (!asCopy) {
      // Identity field: an edit of a template stays a template; a copy leaves
      // _isTemplate at its create-mode default (false) → a real new reminder.
      _isTemplate = r.isTemplate;
      _isEnabled = r.isEnabled;
      _createdAt = r.createdAt;
      _loadedDate = r.startDateTime;
      _loadedRrule = r.rruleString;
    }
  }

  Future<void> _save() async {
    final t = context.tk;
    if (_title.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Give it a title', style: body(13, FontWeight.w600, t.heroInk)),
          backgroundColor: t.ink));
      return;
    }
    final now = DateTime.now();
    // Dateless repeats anchor at today at the chosen time; RRULE expansion
    // finds the next matching weekday from there.
    if (!_needsDate) {
      _date = DateTime(now.year, now.month, now.day, _date.hour, _date.minute);
    }
    // Bake the end condition onto the base rule only at save; _rrule stays the
    // bare FREQ/BYDAY the sheet and _toggleDay manipulate.
    final rrule = _rrule == null
        ? null
        : withEndCondition(_rrule!, until: _until, count: _count);
    // For dateless repeats only the time-of-day (and rrule) is meaningful — the
    // date is normalized to today on every save, so don't let that count as a
    // schedule change. create mode: _loadedDate is null → always "changed".
    final scheduleChanged = rrule != _loadedRrule ||
        (_needsDate
            ? _date != _loadedDate
            : _loadedDate == null ||
                _date.hour != _loadedDate!.hour ||
                _date.minute != _loadedDate!.minute);
    final r = Reminder(
      id: widget.reminderId ?? const Uuid().v4(),
      title: _title.text.trim(),
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
      checklist:
          _checklist.text.trim().isEmpty ? null : _checklist.text.trim(),
      startDateTime: _date,
      timeZone: tz.local.name,
      rruleString: rrule,
      offsetMinutes: _offset,
      snoozeMinutes: _snooze,
      // Keep a paused reminder paused, but re-enable if the user changed the
      // schedule (create mode: _loadedDate is null, so scheduleChanged is true).
      isEnabled: _isEnabled || scheduleChanged,
      isAlarm: _isAlarm,
      challenge: _challenge,
      soundKey: _soundKey,
      vibeKey: _vibeKey,
      nagMinutes: _nag,
      nagCount: _nagCount,
      isTemplate: _isTemplate,
      headsUpMinutes: _headsUp == 0 ? null : _headsUp,
      chainedReminderId: _chainedId,
      chainDelayMinutes: _chainedId == null ? null : _chainDelay,
      // ponytail: free text, no length cap — trim-to-null is the whole input.
      // Tap-to-fill suggestion chips (plan 23) cover typo-avoidance;
      // deliberately not live autocomplete or normalization.
      tag: _tag.text.trim().isEmpty ? null : _tag.text.trim(),
      createdAt: _createdAt ?? now,
      updatedAt: now,
    );
    await ref.read(reminderRepositoryProvider).save(r);
    if (mounted) context.pop();
  }

  Future<void> _pickDateTime() async {
    final d = await showDatePicker(
        context: context,
        initialDate: _date,
        firstDate: DateTime.now().subtract(const Duration(days: 1)),
        lastDate: DateTime.now().add(const Duration(days: 365 * 5)));
    if (d == null || !mounted) return;
    final t = await showTimePicker(
        context: context, initialTime: TimeOfDay.fromDateTime(_date));
    if (t == null) return;
    setState(() => _date = DateTime(d.year, d.month, d.day, t.hour, t.minute));
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
        context: context, initialTime: TimeOfDay.fromDateTime(_date));
    if (t == null) return;
    setState(() =>
        _date = DateTime(_date.year, _date.month, _date.day, t.hour, t.minute));
  }

  // End-date picker for the Ends card. Never before the series anchor.
  Future<DateTime?> _pickUntil() {
    final first = DateUtils.dateOnly(_date);
    final initial = _until != null && !_until!.isBefore(first)
        ? _until!
        : _date.add(const Duration(days: 30));
    return showDatePicker(
        context: context,
        initialDate: initial,
        firstDate: first,
        lastDate: DateTime.now().add(const Duration(days: 365 * 5)));
  }

  // ponytail: a showModalBottomSheet with a ListView of titles is enough — the
  // recurrence sheet is the local precedent for a modal that returns a value.
  // No dedicated picker widget, no new provider.
  Future<void> _pickChainTarget(List<Reminder> chainable) async {
    final t = context.tk;
    final picked = await showModalBottomSheet<String?>(
      context: context,
      backgroundColor: t.surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            ListTile(
              leading: Icon(Icons.block, color: t.ink3),
              title: Text('Nothing', style: body(15, FontWeight.w600, t.ink)),
              onTap: () => Navigator.pop(ctx, ''), // '' = sentinel for clear
            ),
            for (final r in chainable)
              ListTile(
                leading: Icon(
                    r.id == _chainedId ? Icons.check : Icons.notifications_outlined,
                    color: r.id == _chainedId ? t.accent : t.ic1),
                title: Text(r.title, style: body(15, FontWeight.w600, t.ink)),
                onTap: () => Navigator.pop(ctx, r.id),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return; // dismissed the sheet — no change
    setState(() => _chainedId = picked.isEmpty ? null : picked);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tk;
    // Suggestion tags: derived the same way home's filter chips are — strip
    // templates, then distinctTags. `.value ?? []` keeps the field usable during
    // the stream's loading/error microtask (no chips, no crash).
    // ponytail: no "hide the tag already typed" filter and no cap — a Wrap flows
    // to a second line on its own; add a cap only if someone has 30+ tags.
    final suggestions = distinctTags([
      for (final r in ref.watch(remindersStreamProvider).value ?? const <Reminder>[])
        if (!r.isTemplate) r
    ]);
    // ponytail: reuse the list `build` already watches for tag suggestions —
    // no new provider, no dedicated picker widget. Excluding self is the
    // picker-side half of the cycle guard (the DB targetId == id check is the belt).
    final chainable = [
      for (final r in ref.watch(remindersStreamProvider).value ?? const <Reminder>[])
        if (!r.isTemplate && r.id != widget.reminderId) r
    ];
    final chainMatches = chainable.where((r) => r.id == _chainedId);
    final chainTarget = chainMatches.isEmpty ? null : chainMatches.first;
    if (!_loaded) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 40),
          children: [
            // header: X · title · Save
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
              child: Row(children: [
                TkIconButton(icon: Icons.close, onTap: () => context.pop()),
                Expanded(
                  child: Center(
                    child: Text(isEdit ? 'Edit reminder' : 'New reminder',
                        style: body(15, FontWeight.w700, t.ink)),
                  ),
                ),
                GestureDetector(
                  onTap: _save,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                    decoration:
                        BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(12)),
                    child: Text('Save', style: body(14, FontWeight.w700, t.onAccent)),
                  ),
                ),
              ]),
            ),
            // borderless title + notes
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: Column(children: [
                TextField(
                  controller: _title,
                  autofocus: !isEdit,
                  style: body(24, FontWeight.w700, t.ink),
                  decoration: InputDecoration(
                    hintText: 'Reminder title',
                    hintStyle: body(24, FontWeight.w700, t.ink3),
                    border: InputBorder.none,
                  ),
                ),
                TextField(
                  controller: _notes,
                  maxLines: 2,
                  style: body(14, FontWeight.w400, t.ink2, height: 1.5),
                  decoration: InputDecoration(
                    hintText: 'Add notes (optional)',
                    hintStyle: body(14, FontWeight.w400, t.ink3),
                    border: InputBorder.none,
                  ),
                ),
                // ponytail: a plain multi-line textarea, not a per-row add/
                // remove editor with reorder handles. One-item-per-line is the
                // classic lazy checklist input; the items render *as* a
                // checklist on detail + ring. Add a structured editor only if
                // users ask for reordering or inline delete.
                TextField(
                  controller: _checklist,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  style: body(14, FontWeight.w400, t.ink2, height: 1.5),
                  decoration: InputDecoration(
                    hintText: 'Checklist — one item per line (optional)',
                    hintStyle: body(14, FontWeight.w400, t.ink3),
                    border: InputBorder.none,
                  ),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Column(children: [
                // repeat first — it decides what the rest of the form asks for
                TkCard(
                  onTap: () async {
                    final result = await showRecurrenceSheet(context, _rrule, _date);
                    if (result != null) {
                      setState(() {
                        _rrule = result.rrule;
                        // ponytail: only clear on "does not repeat"; changing
                        // DAILY→WEEKLY keeps the same end date, probably intended.
                        if (result.rrule == null) {
                          _until = null;
                          _count = null;
                        }
                      });
                    }
                  },
                  padding: const EdgeInsets.fromLTRB(15, 14, 15, 14),
                  child: Row(children: [
                    Icon(Icons.repeat, size: 20, color: t.ic1),
                    const SizedBox(width: 13),
                    Expanded(child: Text('Repeat', style: body(14, FontWeight.w600, t.ink))),
                    Text(_rrule == null ? 'Does not repeat' : recurrenceLabel(_rrule),
                        style: body(13, FontWeight.w600, t.accentInk)),
                    Icon(Icons.chevron_right, size: 16, color: t.ink3),
                  ]),
                ),
                // ends card: bake UNTIL / COUNT onto a repeating rule so a
                // series can stop on its own. Only shown when it repeats.
                if (_rrule != null) ...[
                  const SizedBox(height: 11),
                  TkCard(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Icon(Icons.event_available, size: 20, color: t.ic1),
                            const SizedBox(width: 13),
                            Text('Ends', style: body(14, FontWeight.w600, t.ink)),
                          ]),
                          const SizedBox(height: 12),
                          TkSegmented<int>(
                            options: const [0, 1, 2],
                            value: _until != null
                                ? 1
                                : _count != null
                                    ? 2
                                    : 0,
                            labelOf: (v) => switch (v) {
                              0 => 'Never',
                              1 => 'On date',
                              _ => 'After',
                            },
                            onChanged: (v) async {
                              if (v == 0) {
                                return setState(() {
                                  _until = null;
                                  _count = null;
                                });
                              }
                              if (v == 1) {
                                final d = await _pickUntil();
                                if (d != null) {
                                  setState(() {
                                    _until = d;
                                    _count = null;
                                  });
                                }
                              } else {
                                final n = await _promptCount(context, _count ?? 10);
                                if (n != null) {
                                  setState(() {
                                    _count = n;
                                    _until = null;
                                  });
                                }
                              }
                            },
                          ),
                          if (_until != null || _count != null) ...[
                            const SizedBox(height: 12),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () async {
                                if (_until != null) {
                                  final d = await _pickUntil();
                                  if (d != null) setState(() => _until = d);
                                } else {
                                  final n = await _promptCount(context, _count!);
                                  if (n != null) setState(() => _count = n);
                                }
                              },
                              child: Row(children: [
                                Expanded(
                                    child: Text(
                                        _until != null ? 'End date' : 'Occurrences',
                                        style: body(14, FontWeight.w400, t.ink2))),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 9, vertical: 4),
                                  decoration: BoxDecoration(
                                      color: t.accentSoft,
                                      borderRadius: BorderRadius.circular(8)),
                                  child: Text(
                                      _until != null
                                          ? DateFormat('EEE, MMM d, y').format(_until!)
                                          : '$_count times',
                                      style: display(13, FontWeight.w600, t.accentInk)),
                                ),
                              ]),
                            ),
                          ],
                        ]),
                  ),
                ],
                const SizedBox(height: 11),
                // when card: full date for once/monthly, time-only for daily/weekly
                TkCard(
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _needsDate ? _pickDateTime : _pickTime,
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(15, 14, 15, 14),
                        decoration:
                            BoxDecoration(border: Border(bottom: BorderSide(color: t.line))),
                        child: Row(children: [
                          Icon(
                              _needsDate
                                  ? Icons.calendar_today_outlined
                                  : Icons.access_time,
                              size: 20,
                              color: t.ic1),
                          const SizedBox(width: 13),
                          Expanded(
                              child: Text(_needsDate ? 'Date & time' : 'Time',
                                  style: body(14, FontWeight.w600, t.ink))),
                          if (_needsDate) ...[
                            Text(_dayShort(_date), style: body(13, FontWeight.w600, t.ink2)),
                            const SizedBox(width: 9),
                          ],
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                            decoration: BoxDecoration(
                                color: t.accentSoft, borderRadius: BorderRadius.circular(8)),
                            child: Text(DateFormat('h:mm a').format(_date),
                                style: display(13, FontWeight.w600, t.accentInk)),
                          ),
                        ]),
                      ),
                    ),
                    if (_isWeekly)
                      Container(
                        padding: const EdgeInsets.fromLTRB(15, 13, 15, 14),
                        decoration:
                            BoxDecoration(border: Border(bottom: BorderSide(color: t.line))),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            for (var i = 0; i < _weekdayCodes.length; i++)
                              GestureDetector(
                                onTap: () => _toggleDay(_weekdayCodes[i]),
                                child: Container(
                                  width: 38,
                                  height: 38,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _byday.contains(_weekdayCodes[i])
                                        ? t.accent
                                        : t.field,
                                    border: Border.all(
                                        color: _byday.contains(_weekdayCodes[i])
                                            ? t.accent
                                            : t.line),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(_weekdayLabels[i],
                                      style: body(
                                          12,
                                          FontWeight.w700,
                                          _byday.contains(_weekdayCodes[i])
                                              ? t.onAccent
                                              : t.ink2)),
                                ),
                              ),
                          ],
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(15, 14, 15, 0),
                      child: Row(children: [
                        Icon(Icons.notifications_outlined, size: 20, color: t.ic1),
                        const SizedBox(width: 13),
                        Expanded(
                            child: Text('Remind me', style: body(14, FontWeight.w600, t.ink))),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(15),
                      child: TkSegmented<int>(
                        options: const [0, 5, -1],
                        value: _offset == 0 || _offset == 5 ? _offset : -1,
                        labelOf: (v) => switch (v) {
                          0 => 'At time',
                          5 => '5 min before',
                          _ => _offset > 5 ? '$_offset min before' : 'Custom',
                        },
                        onChanged: (v) async {
                          if (v >= 0) return setState(() => _offset = v);
                          final custom = await _promptMinutes(context, 'Minutes before');
                          if (custom != null) setState(() => _offset = custom);
                        },
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 11),
                // nag: after firing, re-ring every N minutes until dismissed
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.notification_important_outlined, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Text('Nag until dismissed', style: body(14, FontWeight.w600, t.ink)),
                    ]),
                    const SizedBox(height: 12),
                    TkSegmented<int>(
                      options: const [0, 5, 15, 30],
                      value: _nag,
                      labelOf: (v) => v == 0 ? 'Off' : '$v min',
                      onChanged: (v) => setState(() => _nag = v),
                    ),
                    // ponytail: options 2/4/8 only — the verified ceiling is 8
                    // (see plan 25 window math); no free number, no higher
                    // option the rolling window can't honor.
                    if (_nag > 0) ...[
                      const SizedBox(height: 12),
                      Text('How many times to re-ring before giving up.',
                          style: body(12, FontWeight.w400, t.ink3)),
                      const SizedBox(height: 8),
                      TkSegmented<int>(
                        options: const [2, 4, 8],
                        value: _nagCount,
                        labelOf: (v) => '$v×',
                        onChanged: (v) => setState(() => _nagCount = v),
                      ),
                    ],
                  ]),
                ),
                const SizedBox(height: 11),
                // heads-up: a gentle nudge before the real fire (additive, unlike
                // the offset "Remind me" lead, which shifts the alarm earlier)
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.campaign_outlined, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Text('Heads-up', style: body(14, FontWeight.w600, t.ink)),
                    ]),
                    const SizedBox(height: 4),
                    Text('A gentle notification before it fires — the alarm still rings on time.',
                        style: body(12, FontWeight.w400, t.ink3)),
                    const SizedBox(height: 12),
                    TkSegmented<int>(
                      options: const [0, 5, 10, 30],
                      value: _headsUp,
                      labelOf: (v) => v == 0 ? 'Off' : '$v min',
                      onChanged: (v) => setState(() => _headsUp = v),
                    ),
                  ]),
                ),
                const SizedBox(height: 11),
                // chain: when this reminder is dismissed, arm another to ring N
                // minutes later — one step of a routine advances per dismissal.
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.link, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Text('When dismissed', style: body(14, FontWeight.w600, t.ink)),
                    ]),
                    const SizedBox(height: 4),
                    Text('Ring another reminder a few minutes after this one is dismissed.',
                        style: body(12, FontWeight.w400, t.ink3)),
                    const SizedBox(height: 12),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _pickChainTarget(chainable),
                      child: Row(children: [
                        Expanded(
                            child: Text('Then ring',
                                style: body(14, FontWeight.w400, t.ink2))),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                              color: t.accentSoft, borderRadius: BorderRadius.circular(8)),
                          child: Text(chainTarget?.title ?? 'Nothing',
                              style: display(13, FontWeight.w600, t.accentInk)),
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.chevron_right, size: 16, color: t.ink3),
                      ]),
                    ),
                    if (_chainedId != null) ...[
                      const SizedBox(height: 12),
                      TkSegmented<int>(
                        options: const [5, 10, 15, 30],
                        value: _chainDelay,
                        labelOf: (v) => '$v min',
                        onChanged: (v) => setState(() => _chainDelay = v),
                      ),
                    ],
                  ]),
                ),
                const SizedBox(height: 11),
                // alert style: full alarm vs plain notification
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.alarm, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Text('Alert style', style: body(14, FontWeight.w600, t.ink)),
                    ]),
                    const SizedBox(height: 12),
                    TkSegmented<bool>(
                      options: const [true, false],
                      value: _isAlarm,
                      labelOf: (v) => v ? 'Alarm' : 'Notification',
                      onChanged: (v) => setState(() => _isAlarm = v),
                    ),
                  ]),
                ),
                const SizedBox(height: 11),
                // alarm sound: null = System default, else a bundled catalog tone
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.music_note_outlined, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Text('Alarm sound', style: body(14, FontWeight.w600, t.ink)),
                    ]),
                    const SizedBox(height: 12),
                    TkSegmented<String?>(
                      options: const [null, 'chime', 'classic', 'buzzer'],
                      value: _soundKey,
                      labelOf: soundLabelFor,
                      onChanged: (v) => setState(() => _soundKey = v),
                    ),
                  ]),
                ),
                const SizedBox(height: 11),
                // ponytail: shown for both alert styles (unlike the dismiss-challenge
                // card, which is `if (_isAlarm)`-gated). Notification mode ignores
                // vibeKey today (Out of scope), but hiding the control would just
                // confuse — the setting is harmless and forward-compatible when
                // notification-mode vibration lands.
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.vibration, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Text('Vibration', style: body(14, FontWeight.w600, t.ink)),
                    ]),
                    const SizedBox(height: 12),
                    TkSegmented<String?>(
                      options: const [null, 'gentle', 'strong', 'none'],
                      value: _vibeKey,
                      labelOf: vibeLabelFor,
                      onChanged: (v) => setState(() => _vibeKey = v),
                    ),
                  ]),
                ),
                // dismiss challenge: only meaningful in alarm mode (needs the
                // ring screen to host it), so hidden for notification style.
                if (_isAlarm) ...[
                  const SizedBox(height: 11),
                  TkCard(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Icon(Icons.calculate_outlined, size: 20, color: t.ic1),
                            const SizedBox(width: 13),
                            Text('Dismiss challenge',
                                style: body(14, FontWeight.w600, t.ink)),
                          ]),
                          const SizedBox(height: 12),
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
                        ]),
                  ),
                ],
                const SizedBox(height: 11),
                // snooze card
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.snooze, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Text('Snooze duration', style: body(14, FontWeight.w600, t.ink)),
                    ]),
                    const SizedBox(height: 12),
                    TkSegmented<int>(
                      options: const [5, 10, 15, 30],
                      value: _snooze,
                      labelOf: (v) => '$v min',
                      onChanged: (v) => setState(() => _snooze = v),
                    ),
                  ]),
                ),
                const SizedBox(height: 11),
                // tag card: single free-text tag for home filtering, plus
                // tap-to-fill chips of existing tags (hidden when none exist).
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.label_outline, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Expanded(
                        child: TextField(
                          controller: _tag,
                          style: body(14, FontWeight.w600, t.ink),
                          decoration: InputDecoration(
                            hintText: 'Add a tag (optional)',
                            hintStyle: body(14, FontWeight.w400, t.ink3),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                        ),
                      ),
                    ]),
                    if (suggestions.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      // ponytail: inline pill styled locally (like home's _TagChips),
                      // not a new TkChip widget — a third copy still doesn't earn one.
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final tag in suggestions)
                            GestureDetector(
                              onTap: () => _tag.text = tag,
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
                  ]),
                ),
                const SizedBox(height: 11),
                // save-as-template: a reusable shape that never fires and stays
                // off the home list; instantiated later from the Templates screen.
                TkCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(Icons.dashboard_customize_outlined, size: 20, color: t.ic1),
                      const SizedBox(width: 13),
                      Text('Save as template', style: body(14, FontWeight.w600, t.ink)),
                    ]),
                    const SizedBox(height: 4),
                    Text('A reusable shape that never rings and stays off your home list.',
                        style: body(12, FontWeight.w400, t.ink3)),
                    const SizedBox(height: 12),
                    TkSegmented<bool>(
                      options: const [false, true],
                      value: _isTemplate,
                      labelOf: (v) => v ? 'Template' : 'Reminder',
                      onChanged: (v) => setState(() => _isTemplate = v),
                    ),
                  ]),
                ),
                if (isEdit) ...[
                  const SizedBox(height: 13),
                  GestureDetector(
                    onTap: () async {
                      await ref.read(reminderRepositoryProvider).delete(widget.reminderId!);
                      if (context.mounted) context.go('/');
                    },
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        border: Border.all(color: t.line2),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        const Icon(Icons.delete_outline, size: 17, color: Color(0xFFC25B4A)),
                        const SizedBox(width: 8),
                        Text('Delete reminder',
                            style: body(14, FontWeight.w600, const Color(0xFFC25B4A))),
                      ]),
                    ),
                  ),
                ],
              ]),
            ),
          ],
        ),
      ),
    );
  }

  String _dayShort(DateTime d) {
    final now = DateTime.now();
    if (DateUtils.isSameDay(d, now)) return 'Today';
    if (DateUtils.isSameDay(d, now.add(const Duration(days: 1)))) return 'Tomorrow';
    return DateFormat('EEE, MMM d').format(d);
  }
}

Future<int?> _promptMinutes(BuildContext context, String title) async {
  final ctrl = TextEditingController();
  return showDialog<int>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(suffixText: 'min')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        TextButton(
            onPressed: () => Navigator.pop(d, int.tryParse(ctrl.text)),
            child: const Text('OK')),
      ],
    ),
  );
}

// Like _promptMinutes but for the Ends "After N times" count; clamps to >= 1.
Future<int?> _promptCount(BuildContext context, int initial) async {
  final ctrl = TextEditingController(text: '$initial');
  return showDialog<int>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Number of times'),
      content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(suffixText: 'times')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        TextButton(
            onPressed: () =>
                Navigator.pop(d, (int.tryParse(ctrl.text) ?? 0).clamp(1, 999)),
            child: const Text('OK')),
      ],
    ),
  );
}
