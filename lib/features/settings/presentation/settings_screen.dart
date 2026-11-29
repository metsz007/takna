import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/database/backup.dart';
import '../../../core/theme/theme.dart';
import '../../../core/theme/widgets.dart';
import '../../reminders/presentation/providers.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsState();
}

class _SettingsState extends ConsumerState<SettingsScreen> with WidgetsBindingObserver {
  SharedPreferences? _prefs;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadPrefs();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returned from the system settings app — re-probe permissions through
    // their providers (no direct channel reads; home + banner share these).
    if (state == AppLifecycleState.resumed) {
      ref.invalidate(reliabilityProvider);
      ref.invalidate(batteryUnrestrictedProvider);
      ref.invalidate(overlayGrantedProvider);
    }
  }

  Future<void> _loadPrefs() async {
    _prefs = await SharedPreferences.getInstance();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tk;
    final prefs = _prefs;
    final themeMode = ref.watch(themeModeProvider);
    // Loading defaults to granted (same convention as ReliabilityBanner).
    final reliability = ref.watch(reliabilityProvider);
    final notifGranted = reliability.value?.notifications ?? true;
    final exactGranted = reliability.value?.exactAlarm ?? true;
    final batteryUnrestricted = ref.watch(batteryUnrestrictedProvider).value ?? false;
    final overlayGranted = ref.watch(overlayGrantedProvider).value;
    // A stale past pausedUntil is inert — treat it as not paused for display.
    final rawPaused = ref.watch(pausedUntilProvider).value;
    final pausedUntil =
        (rawPaused != null && rawPaused.isAfter(DateTime.now())) ? rawPaused : null;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: prefs == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.only(bottom: 30),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                    child: Text('Settings', style: body(22, FontWeight.w800, t.ink)),
                  ),
                  const TkSectionLabel('Defaults'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: TkCard(
                      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Default reminder offset', style: body(13.5, FontWeight.w600, t.ink)),
                        const SizedBox(height: 10),
                        TkSegmented<int>(
                          options: const [0, 5, 10],
                          value: prefs.getInt('defaultOffset') ?? 0,
                          labelOf: (v) => v == 0 ? 'At time' : '$v min before',
                          onChanged: (v) async {
                            await prefs.setInt('defaultOffset', v);
                            setState(() {});
                          },
                        ),
                        Container(
                            height: 1,
                            color: t.line,
                            margin: const EdgeInsets.symmetric(vertical: 16)),
                        Text('Default snooze', style: body(13.5, FontWeight.w600, t.ink)),
                        const SizedBox(height: 10),
                        TkSegmented<int>(
                          options: const [5, 10, 15, 30],
                          value: prefs.getInt('defaultSnooze') ?? 5,
                          labelOf: (v) => '$v min',
                          onChanged: (v) async {
                            await prefs.setInt('defaultSnooze', v);
                            setState(() {});
                          },
                        ),
                        Container(
                            height: 1,
                            color: t.line,
                            margin: const EdgeInsets.symmetric(vertical: 16)),
                        Text('Snooze presets', style: body(13.5, FontWeight.w600, t.ink)),
                        const SizedBox(height: 10),
                        // ponytail: options: const [5, 10, 15, 30, 60] — one curated
                        // in-range list reused for all three slots; the whole set is
                        // within 1–720 so the input boundary is clamped by
                        // construction. No new widget, no dialog. Duplicate picks
                        // across slots are allowed and harmless (two identical chips).
                        Text('1st', style: body(12, FontWeight.w500, t.ink3)),
                        const SizedBox(height: 6),
                        TkSegmented<int>(
                          options: const [5, 10, 15, 30, 60],
                          value: prefs.getInt('snoozePreset1') ?? 5,
                          labelOf: (v) => '$v min',
                          onChanged: (v) async {
                            await prefs.setInt('snoozePreset1', v);
                            setState(() {});
                          },
                        ),
                        const SizedBox(height: 10),
                        Text('2nd', style: body(12, FontWeight.w500, t.ink3)),
                        const SizedBox(height: 6),
                        TkSegmented<int>(
                          options: const [5, 10, 15, 30, 60],
                          value: prefs.getInt('snoozePreset2') ?? 10,
                          labelOf: (v) => '$v min',
                          onChanged: (v) async {
                            await prefs.setInt('snoozePreset2', v);
                            setState(() {});
                          },
                        ),
                        const SizedBox(height: 10),
                        Text('3rd', style: body(12, FontWeight.w500, t.ink3)),
                        const SizedBox(height: 6),
                        TkSegmented<int>(
                          options: const [5, 10, 15, 30, 60],
                          value: prefs.getInt('snoozePreset3') ?? 30,
                          labelOf: (v) => '$v min',
                          onChanged: (v) async {
                            await prefs.setInt('snoozePreset3', v);
                            setState(() {});
                          },
                        ),
                        Container(
                            height: 1,
                            color: t.line,
                            margin: const EdgeInsets.symmetric(vertical: 16)),
                        Text('Speak title on ring', style: body(13.5, FontWeight.w600, t.ink)),
                        const SizedBox(height: 10),
                        TkSegmented<bool>(
                          options: const [false, true],
                          value: prefs.getBool('speakTitle') ?? false,
                          labelOf: (v) => v ? 'On' : 'Off',
                          onChanged: (v) async {
                            await prefs.setBool('speakTitle', v);
                            setState(() {});
                          },
                        ),
                        Container(
                            height: 1,
                            color: t.line,
                            margin: const EdgeInsets.symmetric(vertical: 16)),
                        Text('Flash on ring', style: body(13.5, FontWeight.w600, t.ink)),
                        const SizedBox(height: 10),
                        TkSegmented<bool>(
                          options: const [false, true],
                          value: prefs.getBool('flashOnRing') ?? false,
                          labelOf: (v) => v ? 'On' : 'Off',
                          onChanged: (v) async {
                            await prefs.setBool('flashOnRing', v);
                            setState(() {});
                          },
                        ),
                        if (overlayGranted != null) ...[
                          Container(
                              height: 1,
                              color: t.line,
                              margin: const EdgeInsets.symmetric(vertical: 16)),
                          Text('Show over other apps',
                              style: body(13.5, FontWeight.w600, t.ink)),
                          const SizedBox(height: 6),
                          Text(
                            'Open the full alarm screen even while the phone is unlocked and you are using another app. Needs the "Display over other apps" permission.',
                            style: body(12.5, FontWeight.w400, t.ink3, height: 1.5),
                          ),
                          const SizedBox(height: 10),
                          // On only when it will actually work: a revoked or
                          // refused permission reads as Off.
                          TkSegmented<bool>(
                            options: const [false, true],
                            value: overlayGranted &&
                                (prefs.getBool('forceShowAlarm') ?? false),
                            labelOf: (v) => v ? 'On' : 'Off',
                            onChanged: (v) async {
                              await prefs.setBool('forceShowAlarm', v);
                              if (v && !overlayGranted) {
                                await Permission.systemAlertWindow.request();
                                ref.invalidate(overlayGrantedProvider);
                              }
                              if (mounted) setState(() {});
                            },
                          ),
                        ],
                      ]),
                    ),
                  ),
                  const TkSectionLabel('Reliability'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: TkCard(
                      padding: EdgeInsets.zero,
                      child: Column(children: [
                        _permRow(Icons.notifications_outlined, 'Notifications', notifGranted,
                            () async {
                          await ref.read(notificationServiceProvider).requestPermissions();
                          ref.invalidate(reliabilityProvider);
                        }, divider: true),
                        _permRow(Icons.alarm_on_outlined, 'Exact alarms', exactGranted,
                            () async {
                          await Permission.scheduleExactAlarm.request();
                          ref.invalidate(reliabilityProvider);
                        }, divider: true),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => const MethodChannel('takna/settings')
                              .invokeMethod('openAlarmChannelSettings'),
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                            decoration: BoxDecoration(
                                border:
                                    Border(bottom: BorderSide(color: t.line))),
                            child: Row(children: [
                              Icon(Icons.music_note_outlined, size: 20, color: t.ic1),
                              const SizedBox(width: 12),
                              Expanded(
                                  child: Text('Alarm sound',
                                      style: body(14, FontWeight.w600, t.ink))),
                              Icon(Icons.chevron_right, size: 18, color: t.ink3),
                            ]),
                          ),
                        ),
                        _dataRow(Icons.history, 'Alarm history',
                            () => context.push('/history')),
                      ]),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: TkHero(
                      radius: 18,
                      padding: const EdgeInsets.all(17),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Icon(Icons.bolt_outlined, size: 18, color: t.accent),
                          const SizedBox(width: 9),
                          Text('Make alarms reliable', style: body(14, FontWeight.w700, t.heroInk)),
                        ]),
                        const SizedBox(height: 8),
                        Text(
                          'Let Takna ignore battery optimization so alarms always fire on time — even when your phone sleeps overnight.',
                          style: body(12.5, FontWeight.w400, t.heroSub, height: 1.5),
                        ),
                        const SizedBox(height: 13),
                        batteryUnrestricted
                            ? Container(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                                decoration: BoxDecoration(
                                    color: const Color(0x2E57C79A),
                                    borderRadius: BorderRadius.circular(12)),
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  const Icon(Icons.check,
                                      size: 14, color: Color(0xFF8FE3C0)),
                                  const SizedBox(width: 7),
                                  Text('Reliable mode on',
                                      style: body(
                                          13, FontWeight.w700, const Color(0xFF8FE3C0))),
                                ]),
                              )
                            : GestureDetector(
                                onTap: () async {
                                  await Permission.ignoreBatteryOptimizations.request();
                                  ref.invalidate(batteryUnrestrictedProvider);
                                },
                                child: Container(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                                  decoration: BoxDecoration(
                                      color: t.accent,
                                      borderRadius: BorderRadius.circular(12)),
                                  child: Text('Allow unrestricted',
                                      style: body(
                                          13, FontWeight.w700, const Color(0xFF173B44))),
                                ),
                              ),
                      ]),
                    ),
                  ),
                  const TkSectionLabel('Vacation'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: TkCard(
                      padding: EdgeInsets.zero,
                      child: _vacationRow(pausedUntil),
                    ),
                  ),
                  const TkSectionLabel('Appearance'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: TkCard(
                      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Theme', style: body(13.5, FontWeight.w600, t.ink)),
                        const SizedBox(height: 10),
                        TkSegmented<ThemeMode>(
                          options: const [ThemeMode.light, ThemeMode.dark, ThemeMode.system],
                          value: themeMode,
                          labelOf: (m) => switch (m) {
                            ThemeMode.light => 'Light',
                            ThemeMode.dark => 'Dark',
                            _ => 'Auto',
                          },
                          onChanged: (m) => ref.read(themeModeProvider.notifier).set(m),
                        ),
                        // ponytail: lives in the existing Appearance card (sort
                        // order is a display preference, like theme) — reuses
                        // the card + a divider instead of a new
                        // TkSectionLabel/TkCard. Short labels so three options
                        // fit the segmented control, same as Light/Dark/Auto.
                        Container(height: 1, color: t.line,
                            margin: const EdgeInsets.symmetric(vertical: 16)),
                        Text('Sort reminders by',
                            style: body(13.5, FontWeight.w600, t.ink)),
                        const SizedBox(height: 10),
                        TkSegmented<HomeSort>(
                          options: const [HomeSort.nextFire, HomeSort.alphabetical, HomeSort.recentlyAdded],
                          value: ref.watch(homeSortProvider),
                          labelOf: (s) => switch (s) {
                            HomeSort.nextFire => 'Time',
                            HomeSort.alphabetical => 'A–Z',
                            HomeSort.recentlyAdded => 'Recent',
                          },
                          onChanged: (s) => ref.read(homeSortProvider.notifier).set(s),
                        ),
                      ]),
                    ),
                  ),
                  const TkSectionLabel('Data'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: TkCard(
                      padding: EdgeInsets.zero,
                      child: Column(children: [
                        _dataRow(Icons.dashboard_customize_outlined, 'Templates',
                            () => context.push('/templates'), divider: true),
                        _dataRow(Icons.ios_share_outlined, 'Export backup', _export,
                            divider: true),
                        _dataRow(Icons.file_download_outlined, 'Import backup', _import),
                      ]),
                    ),
                  ),
                  const TkSectionLabel('Auto-backup'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: TkCard(
                      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Automatic backup', style: body(13.5, FontWeight.w600, t.ink)),
                        const SizedBox(height: 6),
                        Text(
                          'Keeps a private copy of your reminders on this device. Restore it any time with Import.',
                          style: body(12.5, FontWeight.w400, t.ink3, height: 1.5),
                        ),
                        const SizedBox(height: 10),
                        TkSegmented<bool>(
                          options: const [false, true],
                          value: prefs.getBool('autoBackup') ?? true,
                          labelOf: (v) => v ? 'On' : 'Off',
                          onChanged: (v) async {
                            await prefs.setBool('autoBackup', v);
                            setState(() {});
                          },
                        ),
                        const SizedBox(height: 12),
                        Text(_lastBackupLabel(prefs), style: body(12, FontWeight.w500, t.ink3)),
                        // ponytail: display-only date line, no "back up now" button
                        // — the trigger is automatic; a manual button is what Export
                        // already is.
                      ]),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: FutureBuilder<PackageInfo>(
                      future: PackageInfo.fromPlatform(),
                      builder: (context, snap) => Text(
                        snap.hasData
                            ? 'Takna ${snap.data!.version} (${snap.data!.buildNumber})'
                            : '',
                        textAlign: TextAlign.center,
                        style: body(12, FontWeight.w500, t.ink3),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _permRow(IconData icon, String label, bool granted, VoidCallback onFix,
      {bool divider = false}) {
    final t = context.tk;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
      decoration: divider
          ? BoxDecoration(border: Border(bottom: BorderSide(color: t.line)))
          : null,
      child: Row(children: [
        Icon(icon, size: 20, color: t.ic1),
        const SizedBox(width: 12),
        Expanded(child: Text(label, style: body(14, FontWeight.w600, t.ink))),
        granted
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration:
                    BoxDecoration(color: t.okSoft, borderRadius: BorderRadius.circular(20)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.check, size: 12, color: t.ok),
                  const SizedBox(width: 5),
                  Text('Granted', style: body(11, FontWeight.w700, t.ok)),
                ]),
              )
            : GestureDetector(
                onTap: onFix,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration:
                      BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(20)),
                  child: Text('Allow', style: body(11, FontWeight.w700, t.onAccent)),
                ),
              ),
      ]),
    );
  }

  // Same look as the "Alarm sound" row: icon + label + chevron.
  Widget _dataRow(IconData icon, String label, VoidCallback onTap, {bool divider = false}) {
    final t = context.tk;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
        decoration: divider
            ? BoxDecoration(border: Border(bottom: BorderSide(color: t.line)))
            : null,
        child: Row(children: [
          Icon(icon, size: 20, color: t.ic1),
          const SizedBox(width: 12),
          Expanded(child: Text(label, style: body(14, FontWeight.w600, t.ink))),
          Icon(Icons.chevron_right, size: 18, color: t.ink3),
        ]),
      ),
    );
  }

  // Not paused → a "Pause all alarms" row that opens a date picker. Paused →
  // "Paused until <date>" with a Resume button (styled like the _permRow Allow).
  Widget _vacationRow(DateTime? pausedUntil) {
    final t = context.tk;
    if (pausedUntil == null) {
      return _dataRow(Icons.beach_access_outlined, 'Pause all alarms', _pickPause);
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 15),
      child: Row(children: [
        Icon(Icons.pause_circle_outline, size: 20, color: t.ic1),
        const SizedBox(width: 12),
        Expanded(
            child: Text('Paused until ${DateFormat('MMM d, y').format(pausedUntil)}',
                style: body(14, FontWeight.w600, t.ink))),
        GestureDetector(
          onTap: () async {
            await ref.read(reminderRepositoryProvider).setPausedUntil(null);
            ref.invalidate(pausedUntilProvider);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration:
                BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(20)),
            child: Text('Resume', style: body(11, FontWeight.w700, t.onAccent)),
          ),
        ),
      ]),
    );
  }

  Future<void> _pickPause() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final picked = await showDatePicker(
      context: context,
      firstDate: today.add(const Duration(days: 1)),
      lastDate: today.add(const Duration(days: 365)),
      initialDate: today.add(const Duration(days: 1)),
      helpText: 'Resume alarms on',
    );
    if (picked == null) return; // cancelled — no change
    await ref.read(reminderRepositoryProvider).setPausedUntil(picked);
    ref.invalidate(pausedUntilProvider);
  }

  String _lastBackupLabel(SharedPreferences prefs) {
    final ms = prefs.getInt('lastAutoBackup');
    if (ms == null) return 'Last backup: never';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return 'Last backup: ${DateFormat('MMM d, y').format(d)}';
  }

  Future<void> _export() async {
    final repo = ref.read(reminderRepositoryProvider);
    final rows = await repo.getAll();
    final stamp = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final file = File('${Directory.systemTemp.path}/takna-backup-$stamp.json');
    await file.writeAsString(encodeBackup(rows));
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
  }

  Future<void> _import() async {
    final messenger = ScaffoldMessenger.of(context);
    const group = XTypeGroup(
        label: 'JSON', extensions: ['json'], mimeTypes: ['application/json']);
    final picked = await openFile(acceptedTypeGroups: [group]);
    if (picked == null) return; // user cancelled — silent no-op
    try {
      final rows = decodeBackup(await picked.readAsString());
      await ref.read(reminderRepositoryProvider).importAll(rows);
      messenger.showSnackBar(
          SnackBar(content: Text('Imported ${rows.length} reminders')));
    } catch (_) {
      messenger.showSnackBar(
          const SnackBar(content: Text('Import failed — not a Takna backup')));
    }
  }
}
