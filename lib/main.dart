import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/database/auto_backup.dart';
import 'core/notifications/notification_service.dart';
import 'core/router/router.dart';
import 'core/scheduler/foreground_alarm_watcher.dart';
import 'core/theme/theme.dart';
import 'core/theme/wave_background.dart';
import 'features/reminders/presentation/providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Draw behind the status/nav bars (the splash generator's theme edits
  // otherwise leave an opaque status bar strip).
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.transparent,
    // Android otherwise paints a darkening scrim over the bars "for contrast",
    // which reads as an opaque band on top of the wave background.
    systemStatusBarContrastEnforced: false,
    systemNavigationBarContrastEnforced: false,
  ));
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer();
  container.read(themeModeProvider.notifier).load(prefs);
  container.read(homeSortProvider.notifier).load(prefs);
  final notifications = container.read(notificationServiceProvider);
  await notifications.init();
  // Re-arm the rolling notification window on every launch (self-healing).
  container.read(schedulerProvider).reconcile();

  // Opportunistic safety-net backup — never a background job (see
  // auto_backup.dart). Touches disk only on open, only when >7 days stale.
  if (prefs.getBool('autoBackup') ?? true) {
    unawaited(() async {
      try {
        final rows = await container.read(reminderRepositoryProvider).getAll();
        final dir = await getApplicationDocumentsDirectory();
        final lastMs = prefs.getInt('lastAutoBackup');
        final stamp = await maybeAutoBackup(
          dir: dir,
          rows: rows,
          now: DateTime.now(),
          lastBackup: lastMs == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(lastMs),
        );
        if (stamp != null) {
          await prefs.setInt('lastAutoBackup', stamp.millisecondsSinceEpoch);
        }
      } catch (_) {
        // A backup must NEVER break launch. Silent — next open retries.
      }
    }());
  }
  // ponytail: reuse the already-loaded `prefs` and `container` from above; no
  // new provider or lifecycle observer — the launch path already runs on every
  // open.

  final app = TaknaApp(onboarded: prefs.getBool('onboarded') ?? false);
  final db = container.read(databaseProvider);
  // Full-screen intent / tap launched us: alarm reminders ring, plain
  // notification reminders open their detail page (routeNotificationTap).
  final launchPayload = await notifications.launchPayload();
  if (launchPayload != null) {
    try {
      await routeNotificationTap(launchPayload, db, app.router.go);
    } catch (_) {
      // A DB read that throws before runApp must not black-hole the launch —
      // fall back to the old behavior (always open the alarm screen).
      app.router.go('/alarm', extra: launchPayload);
    }
  }
  // Tap or action button while the app is alive: route body taps, apply
  // Snooze/Dismiss actions (these were previously dropped).
  notifications.onForegroundResponse = (r) => dispatchNotificationResponse(
      r.actionId, r.payload, db, notifications, app.router.go);
  // Foreground firing: Android won't full-screen while the app is active,
  // so a Dart timer takes the app to the alarm screen itself.
  ForegroundAlarmWatcher(container, app.router).start();

  // Launcher long-press shortcuts (plan 27). Guard on `onboarded` so a
  // shortcut never jumps a first-run user past /onboarding.
  const shortcuts = MethodChannel('takna/shortcuts');
  if (app.onboarded) {
    final launchShortcut =
        await shortcuts.invokeMethod<String>('consumeLaunch');
    if (launchShortcut != null) dispatchShortcut(launchShortcut, app.router);
    shortcuts.setMethodCallHandler((c) async {
      // warm start (singleTop → onNewIntent) pushes here
      if (c.method == 'shortcut') {
        dispatchShortcut(c.arguments as String, app.router);
      }
    });
  }

  runApp(UncontrolledProviderScope(container: container, child: app));
}

/// Maps a launcher shortcut id to a route. Unknown ids are a no-op.
void dispatchShortcut(String id, GoRouter router) {
  switch (id) {
    case 'new_reminder':
      router.go('/'); // home under, so Back returns here
      router.push('/add');
    case 'quick_timer':
      router.go('/'); // plan 17's timer chips are the top row here
  }
}

class TaknaApp extends ConsumerStatefulWidget {
  TaknaApp({super.key, required this.onboarded})
      : router = buildRouter(onboarded: onboarded);
  final GoRouter router;
  final bool onboarded;

  @override
  ConsumerState<TaknaApp> createState() => _TaknaAppState();
}

class _TaknaAppState extends ConsumerState<TaknaApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // Re-read permissions when the user returns from system settings so home +
    // detail refresh together. Settings has its own resume observer that also
    // invalidates its extra battery-optimization provider.
    _lifecycle = AppLifecycleListener(
        onResume: () => ref.invalidate(reliabilityProvider));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp.router(
        title: 'Takna',
        theme: themeFor(Brightness.light),
        darkTheme: themeFor(Brightness.dark),
        themeMode: ref.watch(themeModeProvider),
        routerConfig: widget.router,
        debugShowCheckedModeBanner: false,
        // One wave background behind the whole navigator — screens are
        // transparent layers over it, so it never resets or re-mounts.
        builder: (context, child) => WaveBackground(
          animate: true,
          dark: Theme.of(context).brightness == Brightness.dark,
          child: child,
        ),
      );
}
