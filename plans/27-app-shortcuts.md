---
status: in-progress
verified-by:
  - test/app_shortcuts_test.dart
---

# Plan 27 — Android launcher long-press app shortcuts

**Outcome:** Long-pressing Takna's launcher icon shows two static shortcuts —
**New reminder** and **Quick timer** — that jump straight into the flows that
already exist: New reminder deep-links to the `/add` screen; Quick timer lands
on the home screen where plan 17's timer chips (10 / 20 / 60 min) are the first
interactive row. Pure Android manifest + a small intent-tag read in
`MainActivity` + a ~10-line dispatch in `main()`. No new Flutter dependency
(the pubspec has no shortcut plugin and doesn't need one — `go_router` already
does the routing), no DB/scheduler/notification change. Android-only, offline.

## Prereq

None new. Plan 17 (quick timer chips on home, `home_screen.dart:52,217,279`)
and the existing routes (`/add`, `/`) are done. This reuses the *same*
native→Dart launch-handoff idiom that `main()` already uses for notification
taps (`main.dart:39-48` reads a pending payload once at startup and routes it);
shortcuts add one more one-shot "what launched us?" read alongside it.

## What already exists (traced)

- **The launch-handoff pattern to copy.** `main.dart:39-48` already does the
  exact shape this needs: after building `app` + `router`, it asks the platform
  "did something launch us?" (`notifications.launchPayload()`), and if so routes
  once via `app.router.go(...)`. Shortcuts slot in right here — one more
  question ("which shortcut launched us?") and one more `router` call. No new
  lifecycle, no new place to hook.
- **The routes already exist.** `router.dart:90-97` — `GoRoute(path: '/add')`
  builds `AddEditReminderScreen` (create mode when no `copy`/`template`/`id`).
  `router.dart:81` — `GoRoute(path: '/')` is `HomeScreen`. Both are reachable
  with a plain `router.go`/`router.push`; nothing new to register on the Dart
  side.
- **The quick-timer "flow" is already on home.** `home_screen.dart:217` renders
  `const _QuickTimers()` as the first row under the header — the `Icons.timer_outlined`
  "Timer" label + 10/20/60 chips (`home_screen.dart:279-326`). So "deep-link
  into the quick-timer flow" = land the user on `/`; the chips are already the
  top interactive element. No sheet, no new widget, no new route needed.
- **The native MethodChannel idiom is established.** `MainActivity.kt:30-86`
  already registers a `MethodChannel("takna/settings")` in
  `configureFlutterEngine` and handles Dart→native calls (`openAlarmChannelSettings`,
  `playAlarm`, …). A second channel for shortcuts follows the same registration
  spot; plugin/channel setup in `configureFlutterEngine` runs before the Dart
  entrypoint executes, so a Dart `invokeMethod` from `main()` finds the handler
  ready (same guarantee `launchPayload()` relies on).
- **The launcher activity to hang the shortcuts on.** `AndroidManifest.xml:12-35`
  — `.MainActivity`, `exported="true"`, `launchMode="singleTop"`, carrying the
  `MAIN` / `LAUNCHER` intent-filter. Static shortcuts register via a
  `<meta-data android:name="android.app.shortcuts">` inside *this* activity.
  `singleTop` means a shortcut tapped while the app is already alive delivers to
  `onNewIntent`, not a fresh `main()` — so both cold and warm paths must be
  handled.
- **Res dirs already exist.** `res/xml/` (holds `reminder_widget_info.xml`),
  `res/drawable/`, and `res/values/` (`colors.xml`, `styles.xml` — no
  `strings.xml` yet) are all present; the new files drop straight in.

## Context (files this touches)

- `android/app/src/main/res/xml/shortcuts.xml` — **new**; the two static
  `<shortcut>` entries, each an explicit intent to `MainActivity` tagged with a
  distinct action string.
- `android/app/src/main/res/values/strings.xml` — **new**; the four shortcut
  labels (short + long per shortcut). `shortcutShortLabel`/`shortcutLongLabel`
  must be string-resource references, not literals.
- `android/app/src/main/res/drawable/ic_shortcut_add.xml`,
  `ic_shortcut_timer.xml` — **new**; two tiny inline vector drawables (a plus, a
  clock) so the long-press menu shows distinct icons. Self-contained XML, no
  binary assets.
- `android/app/src/main/AndroidManifest.xml` — add one `<meta-data>` line inside
  the `.MainActivity` `<activity>` pointing at `@xml/shortcuts`.
- `android/app/src/main/kotlin/com/metsz007/takna/MainActivity.kt` — read the
  launching intent's action into a `pendingShortcut` field; register a
  `takna/shortcuts` channel that hands it to Dart (cold: on request; warm: push
  on `onNewIntent`).
- `lib/main.dart` — after building `app`, query the channel once and dispatch;
  register a handler for the warm-start push. One small top-level
  `dispatchShortcut(id, router)`.
- `test/app_shortcuts_test.dart` — **new**; widget test of `dispatchShortcut`'s
  id→route mapping (the only Dart logic here; the manifest/native pieces are
  device-verified).

No repository, scheduler, notification-service, DB, model, settings, or
home_screen change. `pubspec.yaml` unchanged — no plugin added.

## Steps

1. **`shortcuts.xml` (new, `res/xml/`).** Two explicit shortcuts; the
   `android:action` string is the tag Dart reads back. Explicit
   `targetPackage`/`targetClass` make each intent explicit, so it launches
   `MainActivity` regardless of the action — no new `<intent-filter>` needed.
   ```xml
   <shortcuts xmlns:android="http://schemas.android.com/apk/res/android">
     <shortcut
         android:shortcutId="new_reminder"
         android:enabled="true"
         android:icon="@drawable/ic_shortcut_add"
         android:shortcutShortLabel="@string/shortcut_new_short"
         android:shortcutLongLabel="@string/shortcut_new_long">
       <intent
           android:action="com.metsz007.takna.NEW_REMINDER"
           android:targetPackage="com.metsz007.takna"
           android:targetClass="com.metsz007.takna.MainActivity" />
     </shortcut>
     <shortcut
         android:shortcutId="quick_timer"
         android:enabled="true"
         android:icon="@drawable/ic_shortcut_timer"
         android:shortcutShortLabel="@string/shortcut_timer_short"
         android:shortcutLongLabel="@string/shortcut_timer_long">
       <intent
           android:action="com.metsz007.takna.QUICK_TIMER"
           android:targetPackage="com.metsz007.takna"
           android:targetClass="com.metsz007.takna.MainActivity" />
     </shortcut>
   </shortcuts>
   ```
   <!-- ponytail: custom action strings, not a data-URI scheme or <extra> — a
        plain action is the most reliably-read carrier from an explicit intent,
        and it needs no new intent-filter/scheme wiring in the manifest. -->

2. **`strings.xml` (new, `res/values/`).** The label strings the shortcuts
   reference (short label ≤ ~10 chars is the Android guidance; long label is the
   menu row text):
   ```xml
   <?xml version="1.0" encoding="utf-8"?>
   <resources>
     <string name="shortcut_new_short">Reminder</string>
     <string name="shortcut_new_long">New reminder</string>
     <string name="shortcut_timer_short">Timer</string>
     <string name="shortcut_timer_long">Quick timer</string>
   </resources>
   ```

3. **Two vector drawables (new, `res/drawable/`).** Minimal Material glyphs so
   the menu isn't two identical app icons. `ic_shortcut_add.xml` = the standard
   `add` path, `ic_shortcut_timer.xml` = the standard `timer`/`schedule` path
   (24dp viewport, single `<path android:fillColor>`), tinted a dark ink so it
   reads on the light shortcut chip. Copy the path data from Material Icons
   `add` and `timer`.
   <!-- ponytail: two throwaway vectors, ~4 lines each, no new asset pipeline.
        If distinct icons ever feel like overkill, both can point at
        @mipmap/ic_launcher and these two files delete — but identical icons
        read worse than the plus/clock, so keep them. -->

4. **Manifest — register the shortcuts (`AndroidManifest.xml`).** Inside the
   `.MainActivity` `<activity>` (the one with `LAUNCHER`), next to the existing
   `NormalTheme` `<meta-data>` (line 27-30), add:
   ```xml
   <meta-data
       android:name="android.app.shortcuts"
       android:resource="@xml/shortcuts" />
   ```

5. **`MainActivity.kt` — read the launch action, hand it to Dart.** Add a
   `pendingShortcut` field, set it from the launching intent, and register a
   `takna/shortcuts` channel. Cold start: Dart pulls it via `consumeLaunch`.
   Warm start (`singleTop` → `onNewIntent`): push it to Dart.
   ```kotlin
   private var shortcutChannel: MethodChannel? = null
   private var pendingShortcut: String? = null

   private fun shortcutIdFrom(intent: Intent?): String? = when (intent?.action) {
       "com.metsz007.takna.NEW_REMINDER" -> "new_reminder"
       "com.metsz007.takna.QUICK_TIMER" -> "quick_timer"
       else -> null
   }
   ```
   In `configureFlutterEngine`, after the existing `takna/settings` channel:
   ```kotlin
   pendingShortcut = shortcutIdFrom(intent)
   shortcutChannel = MethodChannel(
       flutterEngine.dartExecutor.binaryMessenger, "takna/shortcuts")
   shortcutChannel!!.setMethodCallHandler { call, result ->
       if (call.method == "consumeLaunch") {
           result.success(pendingShortcut)   // cold-start hand-off
           pendingShortcut = null
       } else result.notImplemented()
   }
   ```
   And the warm path:
   ```kotlin
   override fun onNewIntent(intent: Intent) {
       super.onNewIntent(intent)
       setIntent(intent)
       shortcutIdFrom(intent)?.let { shortcutChannel?.invokeMethod("shortcut", it) }
   }
   ```
   <!-- ponytail: reuse the established channel idiom (MainActivity.kt:30-86);
        no new plugin, no ShortcutManagerCompat, no dynamic shortcuts — static
        XML covers two fixed entries, which is all this feature is. -->

6. **`main.dart` — dispatch once at startup + on warm push.** Add a top-level
   dispatcher and wire it right after the existing `launchPayload` block
   (`main.dart:48`). Guard on `onboarded` so a shortcut never jumps a first-run
   user past `/onboarding`.
   ```dart
   void dispatchShortcut(String id, GoRouter router) {
     switch (id) {
       case 'new_reminder':
         router.go('/');        // home under, so Back returns here
         router.push('/add');
       case 'quick_timer':
         router.go('/');        // plan 17's timer chips are the top row here
     }
   }
   ```
   In `main()`, after the notification-launch handling:
   ```dart
   const shortcuts = MethodChannel('takna/shortcuts');
   if (app.onboarded) {
     final launchShortcut = await shortcuts.invokeMethod<String>('consumeLaunch');
     if (launchShortcut != null) dispatchShortcut(launchShortcut, app.router);
     shortcuts.setMethodCallHandler((c) async {        // warm-start pushes
       if (c.method == 'shortcut') dispatchShortcut(c.arguments as String, app.router);
     });
   }
   ```
   (Expose `onboarded` on `TaknaApp` — it already takes the flag in its ctor
   `main.dart:60`; store it in a `final bool onboarded` field so `main` can read
   it. Trivial.)
   <!-- ponytail: quick_timer just routes to '/' — the chips already live there
        (home_screen.dart:217), so no bottom sheet, no provider, no new widget.
        If landing on home ever feels too indirect, the upgrade is a modal sheet
        wrapping the existing `_QuickTimers` triggered by a StateProvider home
        watches — deliberately deferred; the always-visible chips make it YAGNI. -->

## Done when

- `test/app_shortcuts_test.dart` (new) passes. Pump a `MaterialApp.router` built
  from `buildRouter(onboarded: true)`, call `dispatchShortcut(...)` on its
  router, `pumpAndSettle`, and assert the mapping:
  - `dispatchShortcut('new_reminder', router)` → the add screen is shown
    (`find.byType(AddEditReminderScreen)` `findsOneWidget`) in create mode.
  - `dispatchShortcut('quick_timer', router)` → home is shown and the timer
    chips are present (`find.text('Timer')` and `find.text('10 min')`
    `findsOneWidget`), proving it lands on plan 17's flow.
  - An unknown id (`dispatchShortcut('nope', router)`) is a no-op — no throw,
    still on the starting route.
  <!-- ponytail: the manifest + Kotlin + drawables have no flutter-test surface;
       they're covered by the device checks below. The one bit of real Dart
       logic (the id→route switch) gets the one test. -->
- `flutter analyze` clean; existing suites still green (this only adds a
  top-level function + a startup branch guarded on `onboarded`).
- [ ] Manual (device/emulator): install, long-press the Takna launcher icon →
  the menu shows **New reminder** (plus icon) and **Quick timer** (clock icon).
- [ ] Manual: with the app **not running**, tap **New reminder** → app cold-starts
  onto the add/edit *create* screen; Back returns to home (not straight to the
  launcher).
- [ ] Manual: with the app **not running**, tap **Quick timer** → app cold-starts
  onto the home screen with the "Timer" 10/20/60 chip row visible; tapping a chip
  sets a timer (plan 17 snackbar).
- [ ] Manual: with the app **already open on Settings**, tap **New reminder** from
  the launcher → it comes to the front and shows the add screen (warm
  `onNewIntent` path), not stuck on Settings.
- [ ] Manual: with the app open, tap **Quick timer** → it comes to the front on
  home with the timer chips.
- [ ] Manual: a first-run (not-onboarded) install → tapping either shortcut lands
  on onboarding, not past it (the `onboarded` guard).

## Out of scope

- **Dynamic / pinned shortcuts** (recent reminders, `ShortcutManagerCompat`,
  most-used durations) — static XML only; add a plugin/dynamic API when there's
  a real per-user list to surface, not before.
- **A quick-timer bottom sheet / modal** on launch — the chips already sit at the
  top of home; routing there is the whole flow. (Noted as the upgrade path in
  step 6 if the indirection ever bites.)
- **Deep-linking to a specific reminder / a "resume last" shortcut** — the two
  create-side actions are the ask.
- **iOS Home Screen quick actions** — Android-only per project memory; iOS
  deferred.
- **A new Flutter dependency** — none needed; `go_router` routes and the existing
  MethodChannel idiom carries the launch tag.
- **Any DB, scheduler, notification, repository, or settings change.**
