import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:raah/app.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/runtime_web.dart';
import 'package:raah/core/subscription_response.dart';
import 'package:raah/ui/subscriptions.dart';

void main() {
  setUp(() async {
    final loader = FontLoader('Vazirmatn')
      ..addFont(rootBundle.load('assets/fonts/Vazirmatn-Regular.ttf'));
    await loader.load();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets(
    'Android home add menu opens the profile and subscription forms',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const camera = MethodChannel('dev.raah.vpn/qr_import');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const scanned = 'trojan://fixture@scanned.example:443#Scanned';
      messenger.setMockMethodCallHandler(camera, (call) async {
        expect(call.method, 'scan');
        return scanned;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(camera, null));
      final controller = VpnController(
        runtime: PreviewVpnRuntime(),
        subscriptionFetcher: (url) async {
          expect(url, 'https://profiles.example/sub');
          return const SubscriptionResponse(
            'trojan://fixture@provider.example:443#Provider',
          );
        },
      );
      await tester.pumpWidget(RaahApp(controller: controller));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Import QR code').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Choose QR image'), findsOneWidget);
      await tester.tap(find.text('Scan QR code'));
      await tester.pumpAndSettle();
      expect(controller.profiles, isEmpty);
      final input = find
          .descendant(
            of: find.byType(ImportDialog),
            matching: find.byType(TextField),
          )
          .last;
      expect(tester.widget<TextField>(input).controller!.text, scanned);
      await tester.tap(find.widgetWithText(FilledButton, 'Add profile'));
      await tester.pumpAndSettle();
      expect(controller.profiles.single.name, 'Scanned');
      final card = tester.getRect(find.byKey(const ValueKey('connection-card')));
      final fastest = tester.getRect(
        find.widgetWithText(OutlinedButton, 'Fastest server'),
      );
      final switchFastest = tester.getRect(
        find.widgetWithText(OutlinedButton, 'Switch fastest'),
      );
      expect(fastest.left, card.left);
      expect(switchFastest.right, card.right);
      expect(fastest.width, switchFastest.width);
      expect(fastest.top, switchFastest.top);
      expect(fastest.top, greaterThan(card.bottom));

      await tester.tap(
        find.byTooltip('Add profile or subscription').hitTestable(),
      );
      await tester.pumpAndSettle();
      expect(find.text('Add subscription').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Add profile').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(ImportDialog), findsOneWidget);
      await tester.tap(find.byTooltip('Close').hitTestable());
      await tester.pumpAndSettle();

      await tester.tap(
        find.byTooltip('Add profile or subscription').hitTestable(),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add subscription').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(ImportDialog), findsNothing);
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.first, 'Manual');
      await tester.enterText(fields.last, 'https://profiles.example/sub');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(controller.subscriptions.single.name, 'Manual');
      expect(controller.profiles.map((p) => p.name), ['Scanned', 'Provider']);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets('import, select, rename, unavailable engine and delete profile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 1050);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = VpnController(runtime: PreviewVpnRuntime());
    await tester.pumpWidget(RaahApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add profile').first);
    await tester.pumpAndSettle();
    final fields = find.descendant(
      of: find.byType(ImportDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.first, 'My private server');
    await tester.enterText(
      fields.last,
      'vless://c14f57de-7d8e-4b76-b63f-303bc53ece42@example.com:443?security=tls&type=tcp#Example',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Add profile'));
    await tester.pumpAndSettle();
    expect(controller.profiles.single.name, 'My private server');
    expect(controller.selectedProfile?.id, controller.profiles.single.id);
    await tester.tap(find.byTooltip('Connect'));
    await tester.pumpAndSettle();
    expect(controller.status.state, 'error');
    expect(find.text('Connected'), findsNothing);
    await _openPage(tester, 'Servers');
    await tester.tap(find.byTooltip('Profile options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Renamed server');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(controller.profiles.single.name, 'Renamed server');
    await tester.tap(find.byTooltip('Profile options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(controller.profiles, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('all pages lay out at phone, tablet and desktop widths', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = VpnController(runtime: PreviewVpnRuntime());
    for (final width in [360.0, 768.0, 1440.0]) {
      tester.view.physicalSize = Size(width, 1000);
      await tester.pumpWidget(
        RaahApp(key: ValueKey(width), controller: controller),
      );
      await tester.pumpAndSettle();
      for (final label in ['Servers', 'Apps', 'Settings', 'Connection']) {
        await _openPage(tester, label);
        expect(tester.takeException(), isNull, reason: '$label at $width');
      }
      if (width >= 1000) {
        for (final label in ['Protocols', 'Logs', 'Subscriptions']) {
          await _openPage(tester, label);
          expect(tester.takeException(), isNull, reason: '$label at $width');
        }
      }
      await tester.pumpWidget(const SizedBox());
    }
    controller.dispose();
  });
  testWidgets(
    'profile JSON editor preserves identity and rejects invalid updates',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 1150);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = VpnController(runtime: PreviewVpnRuntime());
      await controller.initialize();
      await controller.importProfiles(
        'trojan://private-password@old.example.com:443',
        name: 'Original server',
      );
      final original = controller.profiles.single;
      await tester.pumpWidget(RaahApp(controller: controller));
      await tester.pumpAndSettle();
      await _openPage(tester, 'Servers');
      await tester.tap(find.byTooltip('Profile options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit profile'));
      await tester.pumpAndSettle();
      final configField = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'JSON configuration',
      );
      final nameField = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'Profile name',
      );
      expect(
        tester.widget<TextField>(configField).controller?.text,
        original.exportConfig(),
      );
      await tester.enterText(configField, '{bad JSON');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Save profile'),
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Save profile'));
      await tester.pumpAndSettle();
      expect(find.byType(ProfileEditorDialog), findsOneWidget);
      expect(controller.profiles.single.server, 'old.example.com');
      final config =
          jsonDecode(original.exportConfig()) as Map<String, dynamic>;
      (config['outbounds'] as List).single['server'] = 'updated.example.com';
      await tester.enterText(nameField, 'Updated server');
      await tester.enterText(configField, jsonEncode(config));
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Save profile'),
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Save profile'));
      await tester.pumpAndSettle();
      expect(controller.profiles.single.id, original.id);
      expect(controller.profiles.single.importedAt, original.importedAt);
      expect(controller.profiles.single.name, 'Updated server');
      expect(controller.profiles.single.server, 'updated.example.com');
      expect(controller.selectedProfile?.id, original.id);
      await tester.tap(
        find.widgetWithText(OutlinedButton, 'Manage subscriptions'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SubscriptionsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets(
    'OpenVPN import reveals credentials panel and forwards username and password',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = VpnController(runtime: PreviewVpnRuntime());
      await tester.pumpWidget(RaahApp(controller: controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add profile').first);
      await tester.pumpAndSettle();
      final configField = find
          .descendant(
            of: find.byType(ImportDialog),
            matching: find.byType(TextField),
          )
          .last;
      await tester.enterText(
        configField,
        'client\ndev tun\nremote vpn.example.com 1194 udp\npeer-fingerprint 000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\nauth-user-pass\n',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add profile'));
      await tester.pumpAndSettle();
      expect(controller.profiles, isEmpty);
      final user = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'OpenVPN / SSH username',
      );
      final password = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'OpenVPN / SSH password',
      );
      expect(user, findsOneWidget);
      expect(tester.widget<TextField>(password).obscureText, true);
      await tester.enterText(user, 'alice');
      await tester.enterText(password, 'secret with spaces');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Add profile'),
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add profile'));
      await tester.pumpAndSettle();
      expect(controller.profiles.single.protocol, 'openvpn-client');
      final endpoint =
          (controller.profiles.single.config['endpoints'] as List).single
              as Map;
      expect(endpoint['username'], 'alice');
      expect(endpoint['password'], 'secret with spaces');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets(
    'SSH advanced import forwards verified host key separately from the URI',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = VpnController(runtime: PreviewVpnRuntime());
      await tester.pumpWidget(RaahApp(controller: controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add profile').first);
      await tester.pumpAndSettle();
      final configField = find
          .descendant(
            of: find.byType(ImportDialog),
            matching: find.byType(TextField),
          )
          .last;
      await tester.enterText(configField, 'ssh://ssh.example.com:22');
      await tester.tap(find.text('OpenVPN and SSH credentials'));
      await tester.pumpAndSettle();
      Finder field(String label) => find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == label,
      );
      final algorithm = utf8.encode('ssh-ed25519');
      final hostKey =
          'ssh-ed25519 ${base64.encode([0, 0, 0, algorithm.length, ...algorithm, 0, 0, 0, 32, ...List.filled(32, 5)])}';
      await tester.enterText(field('OpenVPN / SSH username'), 'bob');
      await tester.enterText(
        field('OpenVPN / SSH password'),
        'private-password',
      );
      await tester.enterText(field('Verified SSH host key'), hostKey);
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Add profile'),
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add profile'));
      await tester.pumpAndSettle();
      final outbound =
          (controller.profiles.single.config['outbounds'] as List).single
              as Map;
      expect(outbound['user'], 'bob');
      expect(outbound['password'], 'private-password');
      expect(outbound['host_key'], [hostKey]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
}

Future<void> _openPage(WidgetTester tester, String label) async {
  final menu = find.byTooltip('Menu').hitTestable();
  if (menu.evaluate().isNotEmpty) {
    await tester.tap(menu.first);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text(label).hitTestable().first);
  await tester.pumpAndSettle();
}
