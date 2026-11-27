import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/runtime_io.dart';
import 'package:raah/core/runtime_types.dart';
import 'package:raah/core/runtime_web.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('browser preview refuses to report a real VPN connection', () async {
    final runtime = PreviewVpnRuntime();
    expect((await runtime.capabilities()).available, isFalse);
    final status = await runtime.connect(
      config: '{"outbounds":[]}',
      appsMode: 'all',
      packages: const [],
    );
    expect(status.state, 'error');
    expect(status.startedAt, isNull);
    expect((await runtime.status()).isConnected, isFalse);
    await runtime.dispose();
  });

  group('Android native bridge', () {
    const control = MethodChannel('dev.raah.vpn/control');
    const events = MethodChannel('dev.raah.vpn/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    setUp(() {
      messenger.setMockMethodCallHandler(events, (_) async => null);
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(control, null);
      messenger.setMockMethodCallHandler(events, null);
    });

    test('missing native startup response never becomes connected', () async {
      Map<dynamic, dynamic>? arguments;
      messenger.setMockMethodCallHandler(control, (call) async {
        if (call.method == 'connect') arguments = call.arguments as Map;
        return null;
      });
      final runtime = AndroidVpnRuntime();
      final result = await runtime.connect(
        config: 'private-config',
        appsMode: 'include',
        packages: const ['org.example.browser'],
      );
      expect(arguments?['appsMode'], 'include');
      expect(arguments?['packages'], ['org.example.browser']);
      expect(arguments?['config'], 'private-config');
      expect(result.state, 'error');
      expect(result.isConnected, isFalse);
      expect(result.startedAt, isNull);
      await runtime.dispose();
    });

    test('incompatible core is unavailable', () async {
      messenger.setMockMethodCallHandler(
        control,
        (_) async => {'available': true, 'version': '1.14.3'},
      );
      final runtime = AndroidVpnRuntime();
      expect((await runtime.capabilities()).available, isFalse);
      await runtime.dispose();
    });

    test('active tunnel switch uses the replacement command', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(control, (call) async {
        calls.add(call);
        return {'state': 'connected', 'startedAt': 1710000000000};
      });
      final runtime = AndroidVpnRuntime();
      final ActiveTunnelSwitchRuntime switcher = runtime;
      final result = await switcher.replaceActive(
        config: 'replacement-config',
        appsMode: 'exclude',
        packages: const ['org.example.app'],
      );
      expect(calls.single.method, 'replaceActive');
      expect(calls.single.arguments, {
        'config': 'replacement-config',
        'appsMode': 'exclude',
        'packages': ['org.example.app'],
      });
      expect(result.isConnected, isTrue);
      expect(result.startedAt, isNotNull);
      await runtime.dispose();
    });

    test('rejected active switch preserves native connected status', () async {
      messenger.setMockMethodCallHandler(control, (call) async {
        if (call.method == 'status') return {'state': 'connected'};
        throw PlatformException(
          code: 'REPLACEMENT_UNAVAILABLE',
          message: 'private-config',
        );
      });
      final runtime = AndroidVpnRuntime();
      final states = <String>[];
      final subscription = runtime.statuses.listen(
        (status) => states.add(status.state),
      );
      await runtime.status();
      final result = await runtime.replaceActive(
        config: 'private-config',
        appsMode: 'all',
        packages: const [],
      );
      expect(result.state, 'error');
      expect(result.message, isNot(contains('private-config')));
      expect(states, ['connected']);
      await subscription.cancel();
      await runtime.dispose();
    });

    test('raw native exception cannot disclose credentials in UI', () async {
      messenger.setMockMethodCallHandler(control, (_) async {
        throw PlatformException(
          code: 'startup_error',
          message: 'password=do-not-display',
        );
      });
      final runtime = AndroidVpnRuntime();
      final result = await runtime.connect(
        config: 'private-config',
        appsMode: 'all',
        packages: const [],
      );
      expect(result.state, 'error');
      expect(result.message, isNot(contains('do-not-display')));
      await runtime.dispose();
    });
  });
}
