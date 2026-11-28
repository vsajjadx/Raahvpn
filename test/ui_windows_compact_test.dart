import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raah/app.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/latency.dart';
import 'package:raah/core/runtime_web.dart';
import 'package:raah/core/subscription_response.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'Windows compact window keeps profile and navigation controls in reach',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(338, 296);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final runtime = _TestTunnel();
      var usedGiB = 1;
      final controller = VpnController(
        runtime: runtime,
        connectionIdentityProbe: () async =>
            (countryCode: 'JP', ipAddress: '2001:db8::77'),
        publicIpProbe: () async => '192.0.2.42',
        subscriptionFetcher: (_) async => SubscriptionResponse(
          'trojan://password@vpn.example.com:443#Seoul\n'
          'trojan://password@vpn2.example.com:443#Tokyo',
          usage: SubscriptionUsage(
            usedBytes: usedGiB << 30,
            totalBytes: 8 << 30,
          ),
        ),
        latencyProbe: (_) async =>
            const LatencyResult(state: 'ok', milliseconds: 42),
      );
      await controller.initialize();
      await controller.addSubscription(
        name: 'Test subscription',
        url: 'https://example.com/subscription',
      );
      await tester.pumpWidget(RaahApp(controller: controller));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Connect').hitTestable(), findsOneWidget);
      final publicIP = find.text('Public IP  192.0.2.42');
      final usage = find.text('Used 1 GB');
      final remaining = find.text('Remaining 7 GB');
      final total = find.text('Total 8 GB');
      expect(publicIP, findsOneWidget);
      expect(usage, findsOneWidget);
      expect(
        tester.getCenter(usage).dx,
        lessThan(tester.getCenter(remaining).dx),
      );
      expect(
        tester.getCenter(remaining).dx,
        lessThan(tester.getCenter(total).dx),
      );
      LinearProgressIndicator meter() =>
          tester.widget(find.byType(LinearProgressIndicator));
      expect(meter().value, 1 / 8);
      final initialColor = meter().valueColor!.value!;
      expect(
        tester.getTopLeft(usage).dy,
        greaterThan(tester.getBottomLeft(publicIP).dy),
      );
      expect(
        find.ancestor(of: usage, matching: find.byType(AppBar)),
        findsNothing,
      );
      usedGiB = 7;
      await tester.pump(const Duration(minutes: 59));
      expect(find.text('Used 1 GB'), findsOneWidget);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('Used 7 GB'), findsOneWidget);
      expect(find.text('Remaining 1 GB'), findsOneWidget);
      expect(meter().value, 7 / 8);
      expect(meter().valueColor!.value!.r, greaterThan(initialColor.r));
      usedGiB = 8;
      await tester.tap(
        find.byTooltip('Refresh selected subscription').hitTestable(),
      );
      await tester.pumpAndSettle();
      expect(find.text('Remaining 0 B'), findsOneWidget);
      expect(meter().value, 1);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Settings'), findsNothing);
      expect(find.text('Disconnected'), findsNothing);
      expect(find.text('VPN IP  2001:db8::77'), findsNothing);
      expect(find.byTooltip('Import QR code').hitTestable(), findsOneWidget);
      final add = find.byTooltip('Add profile or subscription');
      expect(add.hitTestable(), findsOneWidget);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.text('Add profile').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Add subscription').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Subscription HTTPS URL'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').hitTestable());
      await tester.pumpAndSettle();
      final fastest = find.widgetWithText(OutlinedButton, 'Fastest server');
      expect(fastest.hitTestable(), findsOneWidget);
      final switchFastest = find.widgetWithText(
        OutlinedButton,
        'Switch fastest',
      );
      expect(switchFastest.hitTestable(), findsOneWidget);
      final card = tester.getRect(
        find.byKey(const ValueKey('connection-card')),
      );
      final fastestRect = tester.getRect(fastest);
      final switchRect = tester.getRect(switchFastest);
      expect(fastestRect.left, card.left);
      expect(switchRect.right, card.right);
      expect(fastestRect.width, switchRect.width);
      expect(fastestRect.top, greaterThan(card.bottom));
      final usageRow = tester.getRect(find.byType(LinearProgressIndicator));
      final picker = tester.getRect(find.byTooltip('Choose server'));
      expect(usageRow.top, greaterThan(switchRect.bottom));
      expect(usageRow.bottom, lessThan(picker.top));
      expect(
        tester.getTopLeft(switchFastest).dy,
        tester.getTopLeft(fastest).dy,
      );
      expect(
        tester.getTopLeft(fastest).dy,
        greaterThan(tester.getBottomLeft(find.byTooltip('Connect')).dy),
      );
      await tester.tap(find.byTooltip('Choose server').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tokyo').last.hitTestable());
      await tester.pumpAndSettle();
      expect(controller.selectedProfile?.name, 'Tokyo');
      await tester.tap(find.byTooltip('Menu').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Settings').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Apps').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back to connection').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byTooltip('Connect').hitTestable(), findsOneWidget);
      final flag = find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is AssetImage &&
            (widget.image as AssetImage).assetName == 'assets/flags/jp.png',
      );
      expect(flag, findsNothing);
      await tester.tap(find.byTooltip('Connect').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('connected-shield')), findsOneWidget);
      expect(find.text('Connected'), findsNothing);
      expect(find.text('Tunnel active'), findsNothing);
      expect(find.text('Public IP  192.0.2.42'), findsNothing);
      expect(find.text('VPN IP  2001:db8::77'), findsOneWidget);
      final country = find.text('Japan');
      final timer = find.textContaining(RegExp(r'^\d{2}:\d{2}:\d{2}$'));
      final ping = find.text('42 ms');
      expect(
        tester.getTopLeft(ping).dy,
        greaterThan(tester.getTopLeft(timer).dy),
      );
      expect(country, findsOneWidget);
      expect(
        tester.getTopLeft(country).dy,
        greaterThan(tester.getBottomLeft(timer).dy - 1),
      );
      final background = find.byKey(
        const ValueKey('connection-country-background'),
      );
      expect(background, findsOneWidget);
      expect(
        (tester.widget<Image>(background).image as AssetImage).assetName,
        'assets/flags/jp.png',
      );
      expect(tester.widget<Image>(background).fit, BoxFit.fill);
      expect(
        find.ancestor(of: background, matching: find.byType(ShaderMask)),
        findsNothing,
      );
      expect(flag.hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Choose server').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Seoul').last.hitTestable());
      await tester.pumpAndSettle();
      expect(controller.connectionProfile?.name, 'Seoul');
      expect(controller.status.isConnected, isTrue);
      await tester.tap(switchFastest.hitTestable());
      await tester.pumpAndSettle();
      expect(controller.switchFastestEnabled, isTrue);
      expect(
        find.byTooltip('Turn off automatic server switching'),
        findsOneWidget,
      );
      await tester.tap(switchFastest.hitTestable());
      await tester.pumpAndSettle();
      expect(controller.switchFastestEnabled, isFalse);
      expect(controller.status.isConnected, isTrue);
      await tester.tap(find.byTooltip('Disconnect').hitTestable());
      await tester.pumpAndSettle();
      expect(flag, findsNothing);
      expect(find.text('VPN IP  2001:db8::77'), findsNothing);
      expect(find.text('Japan'), findsNothing);
      expect(find.text('Public IP  192.0.2.42'), findsOneWidget);
      runtime.error = 'The VPN engine stopped. (Engine exit code 1.)';
      await tester.tap(find.byTooltip('Connect').hitTestable());
      await tester.pumpAndSettle();
      final diagnostic = find.text(runtime.error!);
      expect(diagnostic.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(diagnostic).dy, lessThan(296));
      expect(
        tester.getTopLeft(diagnostic).dy,
        lessThan(tester.getTopLeft(find.byTooltip('Choose server')).dy),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets(
    'picker groups subscriptions and exposes direct share and deletion',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      var latencyRequests = 0;
      final controller = VpnController(
        runtime: _TestTunnel(),
        publicIpProbe: () async => null,
        subscriptionFetcher: (url) async => SubscriptionResponse(
          url.endsWith('/alpha')
              ? 'trojan://fixture@alpha.example:443#Alpha%20Node'
              : 'trojan://fixture@beta.example:443#Beta%20Node',
        ),
        latencyProbe: (_) async => ++latencyRequests == 1
            ? const LatencyResult(
                state: 'failed',
                message: 'The VPN server refused the connection.',
              )
            : const LatencyResult(state: 'ok', milliseconds: 123),
      );
      await controller.initialize();
      const providerUrl = 'https://provider.example/alpha#Original';
      await controller.addSubscription(name: 'First plan', url: providerUrl);
      await controller.addSubscription(
        name: 'Second plan',
        url: 'https://provider.example/beta',
      );
      await controller.importProfiles(
        'trojan://fixture@local.example:443#Local',
      );
      await tester.pumpWidget(RaahApp(controller: controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Choose server').hitTestable());
      await tester.pumpAndSettle();

      final first = find.text('First plan');
      final second = find.text('Second plan');
      expect(
        tester.getCenter(first).dy,
        lessThan(tester.getCenter(find.text('Alpha Node').last).dy),
      );
      expect(
        tester.getCenter(second).dy,
        lessThan(tester.getCenter(find.text('Beta Node')).dy),
      );
      expect(find.text('Standalone profiles'), findsOneWidget);
      await tester.tap(find.byTooltip('Subscription actions for First plan'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(find.text(providerUrl, findRichText: true), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Test').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Failed'));
      await tester.pumpAndSettle();
      expect(
        find.text('The VPN server refused the connection.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Retest'));
      await tester.pumpAndSettle();
      expect(latencyRequests, 2);
      expect(find.text('123 ms'), findsOneWidget);

      await tester.tap(find.byTooltip('Profile actions for Alpha Node'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(controller.subscriptions.first.profileIds, isEmpty);
      await tester.tap(find.byTooltip('Subscription actions for First plan'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(controller.subscriptions.single.name, 'Second plan');
      expect(find.text('Choose server'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
}

class _TestTunnel extends PreviewVpnRuntime {
  String? error;
  @override
  Future<EngineCapabilities> capabilities() async =>
      const EngineCapabilities(available: true, version: '1.14.4');

  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async => error == null
      ? VpnStatus(state: 'connected', startedAt: DateTime.now())
      : VpnStatus(state: 'error', message: error);
}
