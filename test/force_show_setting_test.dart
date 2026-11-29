import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:takna/core/theme/theme.dart';
import 'package:takna/core/theme/widgets.dart';
import 'package:takna/features/settings/presentation/settings_screen.dart';

const _permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
const _native = MethodChannel('takna/settings');
const _label = 'Show over other apps';

void main() {
  late int status; // permission_handler: 0 = denied, 1 = granted
  late bool grantOnRequest, supported;
  late int requests;

  setUp(() {
    status = 0;
    grantOnRequest = supported = true;
    requests = 0;
    SharedPreferences.setMockInitialValues({});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_native,
        (c) async => c.method == 'forceShowSupported' ? supported : null);
    m.setMockMethodCallHandler(_permissions, (c) async {
      if (c.method == 'checkPermissionStatus') return status;
      if (c.method == 'requestPermissions') {
        requests++;
        if (grantOnRequest) status = 1;
        return {for (final p in c.arguments as List) p: status};
      }
      return null;
    });
  });

  tearDown(() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_native, null);
    m.setMockMethodCallHandler(_permissions, null);
  });

  // Tall surface so the lazy ListView builds the whole Defaults card.
  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
          theme: themeFor(Brightness.light), home: const SettingsScreen()),
    ));
    await tester.pumpAndSettle();
  }

  // The last On/Off control in the Defaults card (the first TkCard).
  Finder toggle() => find
      .descendant(
          of: find.byType(TkCard).first, matching: find.byType(TkSegmented<bool>))
      .last;
  bool value(WidgetTester tester) =>
      tester.widget<TkSegmented<bool>>(toggle()).value;
  Future<void> tap(WidgetTester tester, String option) async {
    await tester
        .tap(find.descendant(of: toggle(), matching: find.text(option)));
    await tester.pumpAndSettle();
  }

  Future<bool?> pref() async =>
      (await SharedPreferences.getInstance()).getBool('forceShowAlarm');

  testWidgets('turning on requests the permission, then reads On; off clears',
      (tester) async {
    await pump(tester);
    expect(find.text(_label), findsOneWidget);
    expect(value(tester), isFalse);

    await tap(tester, 'On');
    expect(requests, 1);
    expect(value(tester), isTrue);
    expect(await pref(), isTrue);

    await tap(tester, 'Off');
    expect(value(tester), isFalse);
    expect(await pref(), isFalse);
  });

  testWidgets('refused permission never reads On', (tester) async {
    grantOnRequest = false;
    await pump(tester);
    await tap(tester, 'On');
    expect(requests, 1);
    expect(value(tester), isFalse);
  });

  testWidgets('hidden where the device cannot force-show', (tester) async {
    supported = false;
    await pump(tester);
    expect(find.text(_label), findsNothing);
  });
}
