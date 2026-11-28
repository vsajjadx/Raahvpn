import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:raah/app.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/runtime_web.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raah/core/latency.dart';
import 'package:raah/ui/latency_badge.dart';

void main() {
  testWidgets('blocked routing offers an explicit network release', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final runtime = _BlockedUiTunnel();
    final vpn = VpnController(
      runtime: runtime,
      publicIpProbe: () async => null,
    );
    await vpn.initialize();
    await tester.pumpWidget(RaahApp(controller: vpn));
    await tester.pumpAndSettle();
    expect(find.text('Traffic blocked'), findsOneWidget);
    final release = find.text('Allow internet without VPN').hitTestable();
    expect(release, findsOneWidget);
    await tester.tap(release);
    await tester.pumpAndSettle();
    expect(runtime.released, isTrue);
    expect(find.text('Allow internet without VPN'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    vpn.dispose();
  });

  testWidgets(
    'Android shows active tunnel separately from failed HTTPS and allows retest',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      var healthy = false;
      final vpn = VpnController(
        runtime: _UiTunnel(),
        countryProbe: () async => 'GB',
        latencyProbe: (_) async => healthy
            ? const LatencyResult(state: 'ok', milliseconds: 91)
            : const LatencyResult(
                state: 'failed',
                message: 'The HTTPS request timed out.',
              ),
      );
      await vpn.initialize();
      await vpn.importProfiles('trojan://fixture@one.example:443#One');
      await vpn.importProfiles('trojan://fixture@two.example:443#Two');
      await tester.pumpWidget(RaahApp(controller: vpn));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Connect').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Connected'), findsNothing);
      expect(find.text('HTTPS failed').hitTestable(), findsOneWidget);
      expect(
        find.text('The HTTPS request timed out.').hitTestable(),
        findsOneWidget,
      );
      healthy = true;
      await tester.tap(find.text('HTTPS failed').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('91 ms').hitTestable(), findsOneWidget);
      expect(find.text('The HTTPS request timed out.'), findsNothing);
      expect(find.byKey(const ValueKey('connected-shield')), findsOneWidget);
      expect(find.text('Connected'), findsNothing);
      final background = find.byKey(
        const ValueKey('connection-country-background'),
      );
      expect(background, findsOneWidget);
      expect(
        (tester.widget<Image>(background).image as AssetImage).assetName,
        'assets/flags/gb.png',
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Image &&
              widget.image is AssetImage &&
              (widget.image as AssetImage).assetName == 'assets/flags/gb.png',
        ),
        findsNWidgets(2),
      );
      await tester.tap(find.byTooltip('Choose server').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Two').hitTestable());
      await tester.pumpAndSettle();
      expect(vpn.connectionProfile?.name, 'Two');
      expect(vpn.status.isConnected, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      vpn.dispose();
    },
  );

  testWidgets('real delay distinguishes untested, measured and failed states', (
    tester,
  ) async {
    var requests = 0;
    Future<void> show(LatencyResult? result) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LatencyBadge(result: result, onTest: () => requests++),
        ),
      ),
    );
    await show(null);
    expect(find.text('Test'), findsOneWidget);
    await tester.tap(find.byType(TextButton));
    expect(requests, 1);
    await show(const LatencyResult(state: 'ok', milliseconds: 123));
    expect(find.text('123 ms'), findsOneWidget);
    await show(const LatencyResult(state: 'failed'));
    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('0 ms'), findsNothing);
    await show(const LatencyResult(state: 'testing'));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      tester.widget<TextButton>(find.byType(TextButton)).onPressed,
      isNull,
    );
  });
}

class _UiTunnel extends PreviewVpnRuntime {
  @override
  Future<EngineCapabilities> capabilities() async =>
      const EngineCapabilities(available: true, version: '1.14.4');
  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async => VpnStatus(state: 'connected', startedAt: DateTime.now());
}

class _BlockedUiTunnel extends _UiTunnel {
  bool released = false;

  @override
  Future<VpnStatus> status() async => released
      ? const VpnStatus(state: 'disconnected')
      : const VpnStatus(state: 'error', trafficBlocked: true);

  @override
  Future<VpnStatus> disconnect() async {
    released = true;
    return const VpnStatus(state: 'disconnected');
  }
}
