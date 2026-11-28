import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/models.dart';
import 'package:raah/ui/details.dart';
import 'package:raah/ui/protection.dart';
import 'package:raah/ui/subscriptions.dart';
import 'package:raah/core/subscriptions.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Runtime implements VpnRuntime {
  _Runtime({this.supportsPptp = false});

  final bool supportsPptp;
  final events = StreamController<VpnStatus>.broadcast();
  @override
  Stream<VpnStatus> get statuses => events.stream;
  @override
  Future<EngineCapabilities> capabilities() async => EngineCapabilities(
    available: true,
    version: 'test',
    supportsPptp: supportsPptp,
  );
  @override
  Future<VpnStatus> status() async => const VpnStatus(state: 'disconnected');
  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async => VpnStatus(state: 'connected', startedAt: DateTime.now());
  @override
  Future<VpnStatus> disconnect() async =>
      const VpnStatus(state: 'disconnected');
  @override
  Future<List<InstalledApp>> listApps() async => const [
    InstalledApp(id: 'com.example.browser', name: 'Browser'),
  ];
  @override
  Future<void> dispose() => events.close();
}

class _ProtectionVpn extends VpnController {
  _ProtectionVpn(this.report) : super(runtime: _Runtime());
  Map<String, dynamic> report;
  int settingsLaunches = 0;
  int refreshes = 0;
  final List<bool> toggles = [];
  @override
  Map<String, dynamic> get protection => report;
  @override
  Future<void> refreshProtection() async {
    refreshes++;
    notifyListeners();
  }

  @override
  Future<void> setProtection(bool enabled) async {
    toggles.add(enabled);
    report = {...report, 'enabled': enabled};
    notifyListeners();
  }

  @override
  Future<void> openProtectionSettings() async {
    settingsLaunches++;
  }
}

class _SubscriptionsVpn extends VpnController {
  _SubscriptionsVpn() : super(runtime: _Runtime());
  final entries = <VpnSubscription>[];
  int adds = 0;
  int edits = 0;
  int refreshes = 0;
  bool? removedProfiles;
  @override
  bool get preview => false;
  @override
  List<VpnSubscription> get subscriptions => List.unmodifiable(entries);
  @override
  bool get subscriptionsBusy => false;
  @override
  Future<void> addSubscription({
    required String name,
    required String url,
  }) async {
    adds++;
    entries.add(
      VpnSubscription(
        id: 'sub-1',
        name: name,
        url: url,
        profileIds: const ['profile-1'],
      ),
    );
    notifyListeners();
  }

  @override
  Future<void> editSubscription(
    String id, {
    required String name,
    required String url,
  }) async {
    edits++;
    entries[0] = entries[0].copyWith(name: name, url: url);
    notifyListeners();
  }

  @override
  Future<void> refreshSubscription(String id) async {
    refreshes++;
    entries[0] = entries[0].copyWith(lastUpdated: DateTime.utc(2026, 11, 15));
    notifyListeners();
  }

  @override
  Future<void> refreshAllSubscriptions() => refreshSubscription('sub-1');
  @override
  Future<void> deleteSubscription(
    String id, {
    bool removeProfiles = true,
  }) async {
    removedProfiles = removeProfiles;
    entries.clear();
    notifyListeners();
  }
}

class _DiagnosticsVpn extends VpnController {
  _DiagnosticsVpn() : super(runtime: _Runtime());
  @override
  String exportDiagnostics() =>
      '{"engine":"test","logs":[{"message":"[REDACTED]"}]}';
}

Widget _page(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  supportedLocales: const [Locale('en')],
  theme: ThemeData(fontFamily: 'Vazirmatn', useMaterial3: true),
  home: Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: child,
    ),
  ),
);

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

void main() {
  setUp(() async {
    final loader = FontLoader('Vazirmatn')
      ..addFont(rootBundle.load('assets/fonts/Vazirmatn-Regular.ttf'));
    await loader.load();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('Protocols lists Tor as bundled and L2TP as importable', (
    tester,
  ) async {
    final vpn = VpnController(runtime: _Runtime());
    addTearDown(vpn.dispose);
    await tester.pumpWidget(_page(ProtocolsPage(vpn: vpn)));
    await tester.enterText(find.byType(TextField), 'tor');
    await tester.pumpAndSettle();
    expect(find.text('Tor'), findsOneWidget);
    expect(find.text('Bundled'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'L2TP');
    await tester.pumpAndSettle();
    expect(find.text('L2TP / IPsec'), findsOneWidget);
    expect(find.text('Link + JSON'), findsOneWidget);
  });

  testWidgets('PPTP availability follows the installed runtime', (tester) async {
    for (final supported in [false, true]) {
      final vpn = VpnController(runtime: _Runtime(supportsPptp: supported));
      addTearDown(vpn.dispose);
      await vpn.initialize();
      await tester.pumpWidget(_page(ProtocolsPage(vpn: vpn)));
      await tester.enterText(find.byType(TextField), 'pptp');
      await tester.pumpAndSettle();
      final row = find.widgetWithText(Row, 'PPTP');
      expect(
        find.descendant(
          of: row,
          matching: find.text(supported ? 'Link + JSON' : 'Unavailable'),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets(
    'routing mode and installed app selection persist without duplicate entries',
    (tester) async {
      tester.view.physicalSize = const Size(960, 1050);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final vpn = VpnController(runtime: _Runtime());
      await vpn.initialize();
      await tester.pumpWidget(_page(RoutingPage(vpn: vpn)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Only selected apps'));
      await tester.pumpAndSettle();
      expect(vpn.settings.routingMode, RoutingMode.include);
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'Add app'));
      await tester.tap(find.widgetWithText(FilledButton, 'Add app'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Browser'));
      await tester.pumpAndSettle();
      expect(vpn.settings.apps.single.id, 'com.example.browser');
      await tester.tap(find.widgetWithText(FilledButton, 'Add app'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'Browser'))
            .enabled,
        false,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(vpn.settings.apps, hasLength(1));
      await tester.tap(find.byTooltip('Remove from list'));
      await tester.pumpAndSettle();
      expect(vpn.settings.apps, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      vpn.dispose();
    },
  );

  testWidgets(
    'manual Android app rejects invalid identifier then saves valid package',
    (tester) async {
      final vpn = VpnController(runtime: _Runtime());
      await vpn.initialize();
      await tester.pumpWidget(_page(RoutingPage(vpn: vpn)));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, 'Enter manually'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Enter manually'));
      await tester.pumpAndSettle();
      await tester.enterText(_field('Display name'), 'Private app');
      await tester.enterText(_field('Android package ID'), 'not a package');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(vpn.settings.apps, isEmpty);
      expect(find.textContaining('Enter a valid package ID'), findsOneWidget);
      await tester.enterText(
        _field('Android package ID'),
        'com.example.private',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(vpn.settings.apps.single.id, 'com.example.private');
      expect(vpn.settings.apps.single.name, 'Private app');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      vpn.dispose();
    },
  );

  testWidgets('custom DNS and MTU require valid values and explicit save', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final vpn = VpnController(runtime: _Runtime());
    await vpn.initialize();
    await tester.pumpWidget(_page(SettingsPage(vpn: vpn)));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<DnsProvider>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom DNS').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      _field('DNS over HTTPS URL'),
      'http://dns.example/dns-query',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Save custom DNS'));
    await tester.pumpAndSettle();
    expect(vpn.settings.customDns, 'https://1.1.1.1/dns-query');
    await tester.enterText(
      _field('DNS over HTTPS URL'),
      'https://9.9.9.9/dns-query',
    );
    expect(vpn.settings.customDns, 'https://1.1.1.1/dns-query');
    await tester.tap(find.widgetWithText(FilledButton, 'Save custom DNS'));
    await tester.pumpAndSettle();
    expect(vpn.settings.customDns, 'https://9.9.9.9/dns-query');
    await tester.ensureVisible(_field('MTU'));
    await tester.enterText(_field('MTU'), '1200');
    await tester.tap(find.widgetWithText(OutlinedButton, 'Save MTU'));
    await tester.pumpAndSettle();
    expect(vpn.settings.mtu, 1500);
    await tester.enterText(_field('MTU'), '1400');
    await tester.tap(find.widgetWithText(OutlinedButton, 'Save MTU'));
    await tester.pumpAndSettle();
    expect(vpn.settings.mtu, 1400);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    vpn.dispose();
  });
  testWidgets(
    'Android protection uses OS readback and never guesses unknown flags',
    (tester) async {
      final vpn = _ProtectionVpn({
        'supported': true,
        'mode': 'android',
        'canToggle': false,
        'statusAvailable': false,
        'alwaysOnEnabled': null,
        'lockdownEnabled': null,
      });
      await vpn.initialize();
      await tester.pumpWidget(_page(ProtectionPanel(vpn: vpn)));
      await tester.pumpAndSettle();
      expect(find.text('Unknown'), findsNWidgets(2));
      expect(find.byType(Switch), findsNothing);
      await tester.tap(
        find.widgetWithText(OutlinedButton, 'Open Android VPN settings'),
      );
      await tester.pumpAndSettle();
      expect(vpn.settingsLaunches, 1);
      expect(find.text('Unknown'), findsNWidgets(2));
      vpn.report = {
        ...vpn.report,
        'statusAvailable': true,
        'alwaysOnEnabled': true,
        'lockdownEnabled': false,
      };
      await tester.tap(find.byTooltip('Refresh protection status'));
      await tester.pumpAndSettle();
      expect(find.text('Unknown'), findsNothing);
      expect(find.text('On'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);
      expect(vpn.refreshes, greaterThanOrEqualTo(2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      vpn.dispose();
    },
  );

  testWidgets(
    'Windows protection toggle is disabled for split routing and awaits actual state',
    (tester) async {
      final vpn = _ProtectionVpn({
        'supported': true,
        'mode': 'wfp',
        'canToggle': true,
        'statusAvailable': true,
        'enabled': false,
      });
      await vpn.initialize();
      await vpn.updateSettings(
        vpn.settings.copyWith(routingMode: RoutingMode.include),
      );
      await tester.pumpWidget(_page(ProtectionPanel(vpn: vpn)));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
      expect(vpn.toggles, isEmpty);
      await vpn.updateSettings(
        vpn.settings.copyWith(routingMode: RoutingMode.all),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(vpn.toggles, [true]);
      expect(tester.widget<Switch>(find.byType(Switch)).value, true);
      expect(find.text('On'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      vpn.dispose();
    },
  );
  testWidgets(
    'subscription editor validates HTTPS, masks URL tokens, and honors profile retention',
    (tester) async {
      tester.view.physicalSize = const Size(960, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final vpn = _SubscriptionsVpn();
      await vpn.initialize();
      await tester.pumpWidget(_page(SubscriptionsPage(vpn: vpn)));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Add subscription'));
      await tester.pumpAndSettle();
      await tester.enterText(
        _field('Subscription HTTPS URL'),
        'http://provider.example/private?token=secret',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(vpn.adds, 0);
      expect(
        find.textContaining('Enter a valid HTTPS subscription URL'),
        findsOneWidget,
      );
      await tester.enterText(
        _field('Subscription HTTPS URL'),
        'https://provider.example/private?token=secret#Private%20subscription',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(vpn.adds, 1);
      expect(vpn.entries.single.name, 'Private subscription');
      expect(
        vpn.entries.single.url,
        'https://provider.example/private?token=secret',
      );
      expect(find.text('provider.example'), findsOneWidget);
      expect(find.textContaining('token=secret'), findsNothing);
      await tester.tap(find.byTooltip('Subscription options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit name and URL'));
      await tester.pumpAndSettle();
      await tester.enterText(
        _field('Subscription name (optional)'),
        'Renamed subscription',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(vpn.edits, 1);
      expect(vpn.entries.single.name, 'Renamed subscription');
      await tester.tap(find.widgetWithText(TextButton, 'Refresh profiles'));
      await tester.pumpAndSettle();
      expect(vpn.refreshes, 1);
      await tester.tap(find.byTooltip('Subscription options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove subscription'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(vpn.removedProfiles, false);
      expect(vpn.entries, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      vpn.dispose();
    },
  );
  testWidgets(
    'diagnostics preview copies exactly the sanitized controller export',
    (tester) async {
      tester.view.physicalSize = const Size(338, 245);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final vpn = _DiagnosticsVpn();
      await vpn.initialize();
      await tester.pumpWidget(_page(LogsPage(vpn: vpn)));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Export diagnostics'));
      await tester.pumpAndSettle();
      expect(find.text(vpn.exportDiagnostics()), findsOneWidget);
      String? clipboard;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboard = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Copy report'));
      await tester.pumpAndSettle();
      expect(clipboard, vpn.exportDiagnostics());
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      vpn.dispose();
    },
  );

  testWidgets(
    'subscription and protection cards remain usable on a narrow phone',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final subscriptions = _SubscriptionsVpn();
      await subscriptions.initialize();
      subscriptions.entries.add(
        VpnSubscription(
          id: 'sub-1',
          name: 'اشتراک خصوصی سرویس‌دهنده',
          url: 'https://provider.example/private?token=hidden',
          profileIds: const ['a', 'b'],
          lastError: 'دریافت اشتراک ممکن نشد.',
        ),
      );
      await tester.pumpWidget(_page(SubscriptionsPage(vpn: subscriptions)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      subscriptions.dispose();
      final protection = _ProtectionVpn({
        'supported': true,
        'mode': 'android',
        'statusAvailable': true,
        'alwaysOnEnabled': true,
        'lockdownEnabled': true,
      });
      await protection.initialize();
      await tester.pumpWidget(_page(ProtectionPanel(vpn: protection)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      protection.dispose();
    },
  );
}
