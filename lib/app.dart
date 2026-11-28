import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'core/controller.dart';
import 'core/host_environment.dart';
import 'core/ip_map_data.dart';
import 'core/models.dart';
import 'core/profile_backup.dart';
import 'core/profile_files.dart';
import 'core/profile_importer.dart';
import 'core/qr_import.dart';
import 'core/shared_entry.dart';
import 'ui/details.dart';
import 'ui/profile_storage.dart';
import 'ui/library_page_controls.dart';
import 'ui/share_entry.dart';
import 'ui/subscriptions.dart';
import 'ui/latency_badge.dart';
import 'ui/widgets.dart';
import 'ui/windows_connection.dart';

bool get _hasQrCamera =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

bool _hasQrImagePicker(VpnController vpn) =>
    _hasQrCamera ||
    vpn.desktopHost ||
    (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);

enum _QrSource { camera, image }

enum _HomeAddAction { profile, subscription, file }

class RaahApp extends StatelessWidget {
  const RaahApp({super.key, this.controller});
  final VpnController? controller;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Raah VPN',
    debugShowCheckedModeBanner: false,
    locale: const Locale('en'),
    supportedLocales: const [Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(
      useMaterial3: true,
      fontFamily: 'Vazirmatn',
      brightness: Brightness.dark,
      scaffoldBackgroundColor: canvas,
      colorScheme: ColorScheme.fromSeed(
        seedColor: green,
        brightness: Brightness.dark,
        surface: surface,
      ),
      textTheme: const TextTheme(
        bodyMedium: TextStyle(color: ink, height: 1.5),
        bodySmall: TextStyle(color: muted, height: 1.6),
      ),
      dividerColor: line,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: canvas,
        contentPadding: const EdgeInsets.all(16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: line),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: const BorderSide(color: line),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    ),
    home: VpnHome(controller: controller),
  );
}

class VpnHome extends StatefulWidget {
  const VpnHome({super.key, this.controller});
  final VpnController? controller;
  @override
  State<VpnHome> createState() => _VpnHomeState();
}

class _VpnHomeState extends State<VpnHome> with WidgetsBindingObserver {
  late final VpnController vpn;
  final scaffold = GlobalKey<ScaffoldState>();
  Timer? timer;
  Timer? _usageTimer;
  bool _usageInForeground = true;
  int page = 0;
  String query = '';
  int _serverPage = 0;
  late final VoidCallback _stopListeningForFiles;
  bool _readingFiles = false;
  bool _readingQr = false;
  Future<String?>? _publicIp;
  Future<IpMapScene?>? _publicMap;
  static const labels = [
    'Connection',
    'Servers',
    'Apps',
    'Protocols',
    'Settings',
    'Logs',
    'Subscriptions',
  ];
  static const icons = [
    Icons.dashboard_outlined,
    Icons.dns_outlined,
    Icons.call_split_rounded,
    Icons.layers_outlined,
    Icons.tune_rounded,
    Icons.receipt_long_outlined,
    Icons.rss_feed_rounded,
  ];
  bool get connected => vpn.status.isConnected;
  bool get locked => vpn.busy || connected;
  bool get canImport =>
      vpn.ready &&
      vpn.bootError == null &&
      !vpn.busy &&
      !_readingQr &&
      !_readingFiles;
  String? get routingWarning {
    final profile = vpn.connectionProfile;
    return profile == null ? null : ProfileImporter.routingWarning(profile);
  }

  @override
  void initState() {
    super.initState();
    vpn = widget.controller ?? VpnController();
    vpn.addListener(changed);
    WidgetsBinding.instance.addObserver(this);
    vpn.setProbeForeground(true);
    _updatePublicIp();
    unawaited(vpn.initialize());
    _stopListeningForFiles = listenForProfileFiles(
      accepting: () =>
          mounted &&
          page == 0 &&
          canImport &&
          ModalRoute.isCurrentOf(context) == true,
      onFile: _handleFiles,
      onError: toast,
    );
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && connected) setState(() {});
    });
    _usageTimer = Timer.periodic(const Duration(hours: 1), (_) {
      if (_usageInForeground && page == 0) {
        unawaited(vpn.refreshSelectedSubscriptionUsage());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _usageInForeground = state == AppLifecycleState.resumed;
    vpn.setProbeForeground(
      state == AppLifecycleState.resumed,
      allowBackgroundFailover:
          !kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          state != AppLifecycleState.detached,
    );
    if (state == AppLifecycleState.resumed &&
        vpn.status.state == 'disconnected') {
      _publicIp = null;
      changed();
    }
  }

  void _updatePublicIp() {
    if (vpn.ready &&
        vpn.bootError == null &&
        vpn.status.state == 'disconnected' &&
        !vpn.status.trafficBlocked &&
        !vpn.preview) {
      if (_publicIp == null) {
        final ip = vpn.readPublicIp();
        _publicIp = ip;
        _publicMap = ip.then(
          (address) =>
              address == null ? null : IpMapData.shared.locate(address),
        );
      }
    } else {
      _publicIp = null;
      _publicMap = null;
    }
  }

  void changed() {
    if (mounted) {
      _updatePublicIp();
      setState(() {});
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    _usageTimer?.cancel();
    _stopListeningForFiles();
    WidgetsBinding.instance.removeObserver(this);
    vpn.setProbeForeground(false);
    vpn.removeListener(changed);
    if (widget.controller == null) vpn.dispose();
    super.dispose();
  }

  Future<void> act(Future<dynamic> Function() work) async {
    try {
      await work();
    } catch (e) {
      if (mounted) {
        toast(
          e
              .toString()
              .replaceFirst('FormatException: ', '')
              .replaceFirst('Exception: ', ''),
        );
      }
    }
  }

  void toast(String text) => ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
  );
  void navigate(int index) {
    setState(() => page = index);
    scaffold.currentState?.closeDrawer();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final platform = defaultTargetPlatform;
      if (vpn.desktopHost ||
          (!kIsWeb &&
              (platform == TargetPlatform.windows ||
                  (platform == TargetPlatform.android && page == 0)))) {
        return windowsLayout();
      }
      final wide = box.maxWidth >= 1000;
      return Scaffold(
        key: scaffold,
        drawer: wide ? null : Drawer(child: sidebar()),
        appBar: wide
            ? null
            : AppBar(
                backgroundColor: surface,
                title: const SizedBox.shrink(),
                actions: [
                  if (page == 0) ...[homeAddMenu(), subscriptionRefresh()],
                  statusChip(compact: true),
                  const SizedBox(width: 14),
                ],
              ),
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                height: 72,
                selectedIndex: [0, 1, 2, 4].contains(page)
                    ? [0, 1, 2, 4].indexOf(page)
                    : page == 6
                    ? 1
                    : 3,
                onDestinationSelected: (i) => navigate([0, 1, 2, 4][i]),
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.dashboard_outlined),
                    label: 'Connection',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.dns_outlined),
                    label: 'Servers',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.call_split_rounded),
                    label: 'Apps',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.tune_rounded),
                    label: 'Settings',
                  ),
                ],
              ),
        body: SafeArea(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wide) SizedBox(width: 235, child: sidebar()),
              Expanded(
                child: Column(
                  children: [
                    if (wide)
                      Container(
                        height: 82,
                        padding: const EdgeInsets.symmetric(horizontal: 36),
                        decoration: const BoxDecoration(
                          color: surface,
                          border: Border(bottom: BorderSide(color: line)),
                        ),
                        child: Row(
                          children: [
                            const Text(
                              'Workspace',
                              style: TextStyle(color: muted, fontSize: 12),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 12),
                              child: Icon(
                                Icons.chevron_left,
                                size: 16,
                                color: muted,
                              ),
                            ),
                            Text(
                              labels[page],
                              style: const TextStyle(fontSize: 12),
                            ),
                            const Spacer(),
                            if (page == 0) ...[
                              homeAddMenu(),
                              subscriptionRefresh(),
                            ],
                            statusChip(),
                          ],
                        ),
                      ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.all(wide ? 34 : 18),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1200),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (!vpn.ready)
                                  const Padding(
                                    padding: EdgeInsets.only(bottom: 18),
                                    child: LinearProgressIndicator(
                                      minHeight: 2,
                                    ),
                                  ),
                                if (vpn.bootError != null)
                                  Notice(
                                    icon: Icons.error_outline,
                                    text: vpn.bootError!,
                                    error: true,
                                  ),
                                if (page != 0 &&
                                    vpn.status.state == 'error' &&
                                    vpn.status.message != null)
                                  Notice(
                                    icon: Icons.error_outline,
                                    text: vpn.status.message!,
                                    error: true,
                                  ),
                                currentPage(),
                                const SizedBox(height: 30),
                                const Text(
                                  ' ',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 10, color: muted),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget currentPage() => switch (page) {
    0 => dashboard(),
    1 => profilesPage(),
    2 => RoutingPage(vpn: vpn),
    3 => ProtocolsPage(vpn: vpn),
    4 => SettingsPage(vpn: vpn),
    6 => SubscriptionsPage(vpn: vpn),
    _ => LogsPage(vpn: vpn),
  };

  Future<void> windowAction(String action) async {
    try {
      await callDesktopHost('windowAction', {'action': action});
    } catch (_) {
      if (mounted && action != 'move') toast('Window control unavailable.');
    }
  }

  Widget windowsLayout() {
    final home = page == 0;
    final statusError = vpn.status.state == 'error' ? vpn.status.message : null;
    final warning = routingWarning;
    return Scaffold(
      key: scaffold,
      backgroundColor: windowsCanvas,
      appBar: AppBar(
        toolbarHeight: 44,
        backgroundColor: windowsCanvas,
        surfaceTintColor: Colors.transparent,
        automaticallyImplyLeading: false,
        titleSpacing: 6,
        title: SizedBox(
          height: 44,
          child: Row(
            children: [
              if (!home)
                IconButton(
                  tooltip: 'Back to connection',
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  onPressed: () => navigate(0),
                ),
              windowsMenu(),
              if (home) ...[
                if (_hasQrImagePicker(vpn))
                  IconButton(
                    tooltip: 'Import QR code',
                    onPressed: canImport ? importQrFromHome : null,
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
                  ),
                homeAddMenu(),
                subscriptionRefresh(),
              ],
              Expanded(
                child: vpn.desktopHost
                    ? Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (event) {
                          if (event.buttons == kPrimaryButton) {
                            unawaited(windowAction('move'));
                          }
                        },
                        child: const SizedBox.expand(),
                      )
                    : const SizedBox.shrink(),
              ),
              if (vpn.desktopHost) ...[
                IconButton(
                  tooltip: 'Minimize window',
                  icon: const Icon(Icons.remove_rounded, size: 19),
                  onPressed: () => windowAction('minimize'),
                ),
                IconButton(
                  tooltip: 'Close to tray',
                  icon: const Icon(Icons.close_rounded, size: 19),
                  onPressed: () => windowAction('close'),
                ),
              ],
            ],
          ),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: home ? 420 : 920),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (home) connectionPanel() else currentPage(),
                  if (vpn.bootError != null || (!home && statusError != null))
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Notice(
                        text: vpn.bootError ?? statusError!,
                        icon: Icons.error_outline,
                        error: true,
                      ),
                    ),
                  if (home && warning != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Notice(text: warning),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget homeAddMenu() => PopupMenuButton<_HomeAddAction>(
    tooltip: 'Add profile or subscription',
    icon: const Icon(Icons.add_rounded, size: 23),
    enabled: canImport,
    position: PopupMenuPosition.under,
    onSelected: (action) => switch (action) {
      _HomeAddAction.profile => importDialog(),
      _HomeAddAction.subscription => addSubscriptionFromHome(),
      _HomeAddAction.file => _chooseFiles(),
    },
    itemBuilder: (_) => [
      const PopupMenuItem(
        value: _HomeAddAction.profile,
        child: Text('Add profile'),
      ),
      PopupMenuItem(
        value: _HomeAddAction.subscription,
        enabled: !vpn.preview,
        child: const Text('Add subscription'),
      ),
      const PopupMenuItem(
        value: _HomeAddAction.file,
        child: Text('Import files'),
      ),
    ],
  );

  Future<void> _chooseFiles() async {
    if (!canImport) return;
    try {
      final files = await chooseProfileFiles();
      if (mounted && files != null && canImport) await _handleFiles(files);
    } on FormatException catch (error) {
      if (mounted) toast(error.message.toString());
    } catch (_) {
      if (mounted) toast('Could not open the selected files.');
    }
  }

  Future<void> _handleFiles(List<ProfileFileReader> files) async {
    if (!canImport || files.isEmpty) return;
    setState(() => _readingFiles = true);
    String? needsCredentials;
    try {
      if (files.length == 1) {
        final file = await files.single();
        if (!mounted) return;
        if (isBackupFile(file.name, file.bytes)) {
          final result = await vpn.restoreBackup(file.bytes);
          if (mounted) toast(backupImportMessage(result));
        } else {
          final text = profileFileText(file);
          try {
            final count = await vpn.importProfiles(text);
            if (mounted) toast('Imported $count profile(s).');
          } on FormatException catch (error) {
            if (error is! OpenVpnCredentialsRequired &&
                !text.trim().startsWith('ssh://')) {
              rethrow;
            }
            needsCredentials = text;
          }
        }
      } else {
        if (files.length >= 24) toast('Importing ${files.length} files…');
        final result = await vpn.importFileBatch(files);
        if (mounted) {
          toast(
            'Imported ${result.profiles} profile(s) and ${result.subscriptions} subscription(s). Skipped ${result.skipped} file(s).',
          );
        }
      }
    } on FormatException catch (error) {
      if (mounted) toast(error.message.toString());
    } catch (_) {
      if (mounted) toast('Could not import the selected files.');
    } finally {
      if (mounted) setState(() => _readingFiles = false);
    }
    if (mounted && needsCredentials != null) {
      await importDialog(initialText: needsCredentials);
    }
  }

  Widget windowsMenu() => PopupMenuButton<int>(
    tooltip: 'Menu',
    icon: const Icon(Icons.menu_rounded, size: 22),
    position: PopupMenuPosition.under,
    color: const Color(0xff1b2533),
    onSelected: navigate,
    itemBuilder: (_) => [
      for (var index = 0; index < labels.length; index++)
        if (index != page)
          PopupMenuItem(
            value: index,
            height: 36,
            child: Row(
              children: [
                Icon(icons[index], size: 17, color: muted),
                const SizedBox(width: 12),
                Text(labels[index]),
              ],
            ),
          ),
    ],
  );

  Future<void> chooseServer() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => AnimatedBuilder(
        animation: vpn,
        builder: (context, _) {
          final profiles = vpn.profiles;
          final chosen = vpn.selectedProfile?.id;
          final maxHeight = MediaQuery.sizeOf(context).height * 0.45;
          return SimpleDialog(
            title: Row(
              children: [
                const Expanded(child: Text('Choose server')),
                IconButton(
                  tooltip: 'Test all',
                  onPressed: vpn.testingAllLatency
                      ? null
                      : () => unawaited(vpn.testAllLatencies()),
                  icon: const Icon(Icons.speed_rounded),
                ),
              ],
            ),
            insetPadding: const EdgeInsets.all(12),
            children: [
              SizedBox(
                width: 420,
                height: (profiles.length * 50.0).clamp(0.0, maxHeight),
                child: ListView.builder(
                  padding: EdgeInsets.zero,
                  itemCount: profiles.length,
                  itemBuilder: (context, index) {
                    final profile = profiles[index];
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 2,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextButton.icon(
                              onPressed: () =>
                                  Navigator.pop(context, profile.id),
                              icon: Icon(
                                profile.id == chosen
                                    ? Icons.check_rounded
                                    : Icons.dns_outlined,
                                size: 18,
                              ),
                              label: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  profile.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ),
                          LatencyBadge(
                            result: vpn.profileLatency(profile.id),
                            onTest: () =>
                                unawaited(vpn.testProfileLatency(profile.id)),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && selected != null && !vpn.busy) {
      await act(() => vpn.selectProfile(selected));
    }
  }

  Widget sidebar() => Container(
    padding: const EdgeInsets.fromLTRB(17, 34, 17, 24),
    decoration: const BoxDecoration(
      color: surface,
      border: Border(left: BorderSide(color: line)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 18),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              for (int i = 0; i < labels.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: Material(
                    color: page == i ? paleGreen : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => navigate(i),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 14,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              icons[i],
                              size: 21,
                              color: page == i ? green : muted,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                labels[i],
                                style: TextStyle(
                                  fontSize: 12,
                                  color: page == i ? green : muted,
                                  fontWeight: page == i
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                            if (page == i)
                              Container(
                                width: 5,
                                height: 5,
                                decoration: const BoxDecoration(
                                  color: green,
                                  shape: BoxShape.circle,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: canvas,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.memory_rounded, color: green, size: 18),
                  SizedBox(width: 8),
                  Text('Engine', style: TextStyle(fontSize: 12)),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                vpn.capabilities.version ??
                    (vpn.preview
                        ? 'Browser preview'
                        : vpn.ready
                        ? 'Engine unavailable'
                        : 'Checking'),
                style: const TextStyle(fontSize: 10, color: muted),
              ),
              const SizedBox(height: 8),
              Text(
                vpn.preview
                    ? 'Browser preview'
                    : vpn.desktopHost
                    ? 'Windows host'
                    : vpn.capabilities.available
                    ? 'Native engine ready'
                    : 'Not ready',
                style: TextStyle(
                  fontSize: 10,
                  color: vpn.capabilities.available ? green : muted,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Android + Windows',
                textDirection: TextDirection.ltr,
                style: TextStyle(fontSize: 10, color: muted),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget subscriptionRefresh() {
    final subscription = vpn.selectedSubscription;
    if (subscription == null || vpn.preview) return const SizedBox.shrink();
    return IconButton(
      tooltip: 'Refresh selected subscription',
      icon: vpn.subscriptionsBusy
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.sync_rounded, size: 19),
      onPressed: !vpn.ready || vpn.busy
          ? null
          : () => act(() async {
              await vpn.refreshSubscription(subscription.id);
              if (mounted) toast('Subscription refreshed.');
            }),
    );
  }

  bool get canFindFastest =>
      vpn.ready &&
      vpn.capabilities.available &&
      !vpn.busy &&
      !vpn.testingFastestServer &&
      !vpn.testingAllLatency &&
      vpn.profiles.isNotEmpty;

  Future<void> findFastestServer() => act(() async {
    await vpn.connectFastestServer();
    final message = vpn.fastestServerMessage;
    if (mounted && message != null) toast(message);
  });

  Future<void> toggleSwitchFastest() => act(() async {
    if (vpn.switchFastestEnabled) {
      vpn.stopSwitchFastest();
    } else {
      await vpn.switchFastestServer();
      final message = vpn.fastestServerMessage;
      if (mounted && !vpn.switchFastestEnabled && message != null) {
        toast(message);
      }
    }
  });

  Widget fastestServerActions({bool fillWidth = false}) {
    final active = vpn.switchFastestEnabled;
    final buttonStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      side: const BorderSide(color: Color(0xff2b3949)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: fillWidth ? MainAxisSize.max : MainAxisSize.min,
          children: [
            Flexible(
              fit: fillWidth ? FlexFit.tight : FlexFit.loose,
              child: OutlinedButton(
                onPressed: canFindFastest ? findFastestServer : null,
                style: buttonStyle,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    vpn.testingFastestServer && !active
                        ? 'Testing servers…'
                        : 'Fastest server',
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              fit: fillWidth ? FlexFit.tight : FlexFit.loose,
              child: Tooltip(
                message: active ? 'Turn off automatic server switching' : 'Switch automatically if the active server stops responding',
                child: Semantics(
                  toggled: active,
                  child: OutlinedButton(
                    onPressed: active || canFindFastest
                        ? toggleSwitchFastest
                        : null,
                    style: active
                        ? buttonStyle.copyWith(
                            foregroundColor: const WidgetStatePropertyAll(
                              green,
                            ),
                            side: const WidgetStatePropertyAll(
                              BorderSide(color: green),
                            ),
                          )
                        : buttonStyle,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (active) ...[
                            const Icon(Icons.check_rounded, size: 14),
                            const SizedBox(width: 4),
                          ],
                          const Text('Switch fastest'),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (active && vpn.testingFastestServer)
          const Padding(
            padding: EdgeInsets.only(left: 4),
            child: Text(
              'Testing servers…',
              style: TextStyle(fontSize: 11, color: muted),
            ),
          )
        else if (active && vpn.failoverMessage != null)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(
              vpn.failoverMessage!,
              style: const TextStyle(fontSize: 11, color: muted),
            ),
          ),
      ],
    );
  }

  Widget statusChip({bool compact = false}) => Tag(
    compact
        ? (connected
              ? (vpn.connectionVerified ? 'Connected' : 'Tunnel active')
              : vpn.status.isConnecting
              ? 'Connecting'
              : 'Disconnected')
        : connected
        ? 'Tunnel active'
        : vpn.status.isConnecting
        ? 'Connecting'
        : 'Disconnected',
    color: connected ? green : muted,
    dot: true,
  );
  Widget heading(String title, String subtitle, {Widget? action}) => Padding(
    padding: const EdgeInsets.only(bottom: 26),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      runSpacing: 16,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 27,
                fontWeight: FontWeight.w800,
                height: 1.5,
                color: ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(subtitle, style: const TextStyle(color: muted, fontSize: 12)),
          ],
        ),
        ?action,
      ],
    ),
  );

  Widget dashboard() => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: connectionPanel(),
    ),
  );

  Widget connectionPanel() => WindowsConnection(
    status: vpn.status,
    elapsed: elapsed(),
    subscriptionUsage: vpn.selectedSubscriptionUsage,
    diagnostic: vpn.status.state == 'error'
        ? vpn.status.message
        : connected &&
              !vpn.failoverInProgress &&
              vpn.connectionLatency?.state == 'failed'
        ? vpn.connectionLatency?.message
        : null,
    latency: connected ? connectionDelay() : null,
    fastestAction: vpn.profiles.isEmpty
        ? null
        : fastestServerActions(fillWidth: true),
    profile: vpn.connectionProfile,
    exitCountryCode: vpn.exitCountryCode,
    exitIpAddress: vpn.exitIpAddress,
    publicIp: _publicIp,
    publicMap: _publicMap,
    exitMap: vpn.exitMapScene,
    onReleaseNetwork: vpn.status.trafficBlocked && !connected && !vpn.busy
        ? () => act(vpn.disconnect)
        : null,
    onPower: !vpn.ready || (vpn.busy && !vpn.status.isConnecting && !connected)
        ? null
        : toggleConnection,
    onChoose: !vpn.ready || vpn.busy
        ? null
        : vpn.profiles.isEmpty
        ? importDialog
        : chooseServer,
  );

  Widget connectionDelay() => vpn.failoverInProgress
      ? const Text(
          'Switching server…',
          style: TextStyle(fontSize: 11, color: muted),
        )
      : LatencyBadge(
          result: vpn.connectionLatency,
          onTest: () => unawaited(vpn.refreshConnectionLatency()),
          connected: true,
        );

  String elapsed() {
    final at = vpn.status.startedAt;
    if (!connected || at == null) return '—';
    final d = DateTime.now().difference(at);
    return '${d.inHours.toString().padLeft(2, '0')}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  Widget empty() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 32),
    child: Column(
      children: [
        const Icon(Icons.dns_outlined, color: muted, size: 40),
        const SizedBox(height: 16),
        const Text(
          'No profiles yet',
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
        const SizedBox(height: 7),
        const Text(
          'Import a connection link, JSON, WireGuard or OpenVPN file.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: muted),
        ),
        const SizedBox(height: 16),
        TextButton.icon(
          onPressed: canImport ? importDialog : null,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Add profile'),
        ),
      ],
    ),
  );
  Widget profilesPage() {
    final profiles = vpn.profiles;
    final filtered = query.isEmpty
        ? profiles
        : profiles
              .where(
                (p) => '${p.name} ${p.server} ${p.protocol}'
                    .toLowerCase()
                    .contains(query),
              )
              .toList();
    const pageSize = 32;
    final pages = (filtered.length / pageSize).ceil();
    final current = pages == 0 ? 0 : _serverPage.clamp(0, pages - 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading(
          'Servers',
          'Import and manage your connection profiles.',
          action: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              OutlinedButton.icon(
                onPressed: () => navigate(6),
                icon: const Icon(Icons.rss_feed_rounded, size: 18),
                label: const Text('Manage subscriptions'),
              ),
              OutlinedButton.icon(
                onPressed:
                    vpn.testingAllLatency ||
                        vpn.testingFastestServer ||
                        vpn.status.isBusy
                    ? null
                    : () => unawaited(vpn.testAllLatencies()),
                icon: const Icon(Icons.speed_rounded, size: 18),
                label: Text(vpn.testingAllLatency ? 'Testing…' : 'Test all'),
              ),
              fastestServerActions(),
              FilledButton.icon(
                onPressed: canImport ? importDialog : null,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add profile'),
              ),
            ],
          ),
        ),
        TextField(
          onChanged: (value) => setState(() {
            query = value.toLowerCase();
            _serverPage = 0;
          }),
          decoration: const InputDecoration(
            hintText: 'Search name, address or protocol…',
            prefixIcon: Icon(Icons.search_rounded),
          ),
        ),
        const SizedBox(height: 20),
        Panel(
          child: profiles.isEmpty
              ? empty()
              : Column(
                  children: [
                    if (pages > 1)
                      LibraryPageControls(
                        page: current,
                        count: pages,
                        onChanged: (page) => setState(() => _serverPage = page),
                      ),
                    for (final profile
                        in filtered.skip(current * pageSize).take(pageSize))
                      profileRow(profile, actions: true),
                    if (filtered.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(30),
                        child: Text('No matching profiles.'),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 18),
        Notice(
          icon: Icons.key_outlined,
          text: vpn.preview
              ? 'Profiles in the browser preview last only for this session.'
              : 'Profiles are stored securely on this device.',
        ),
      ],
    );
  }

  Widget profileRow(VpnProfile p, {bool actions = false}) {
    final selected = p.id == vpn.selectedProfile?.id;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: selected ? paleGreen : surface,
        border: Border.all(
          color: selected ? green.withValues(alpha: .24) : line,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 6,
          ),
          leading: Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: selected ? paleGreen : canvas,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.public_rounded,
              size: 21,
              color: selected ? green : muted,
            ),
          ),
          title: Text(
            p.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p.server.isEmpty ? 'Advanced profile' : '${p.server}:${p.port}',
                textDirection: TextDirection.ltr,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: muted),
              ),
              LatencyBadge(
                result: vpn.profileLatency(p.id),
                onTest: vpn.status.isBusy
                    ? null
                    : () => unawaited(vpn.testProfileLatency(p.id)),
              ),
            ],
          ),
          onTap: vpn.busy ? null : () => act(() => vpn.selectProfile(p.id)),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tag(p.protocol.toUpperCase(), color: selected ? green : muted),
              if (!actions) ...[
                const SizedBox(width: 8),
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 19,
                  color: selected ? green : muted,
                ),
              ],
              if (actions)
                PopupMenuButton<String>(
                  tooltip: 'Profile options',
                  onSelected: (v) => profileAction(v, p),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'edit',
                      enabled: !locked,
                      child: const Text('Edit profile'),
                    ),
                    PopupMenuItem(
                      value: 'rename',
                      enabled: !locked,
                      child: const Text('Rename'),
                    ),
                    const PopupMenuItem(
                      value: 'share',
                      child: Text('Share profile'),
                    ),
                    PopupMenuItem(
                      value: 'export',
                      enabled: !locked,
                      child: const Text('Copy configuration'),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      enabled: !locked,
                      child: const Text(
                        'Delete profile',
                        style: TextStyle(color: Colors.red),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> toggleConnection() async {
    if (connected || vpn.status.isConnecting) {
      await act(vpn.disconnect);
    } else if (vpn.profiles.isEmpty) {
      await importDialog();
    } else {
      await act(vpn.connect);
    }
  }

  Future<void> importQrFromHome() async {
    if (!canImport) return;
    setState(() => _readingQr = true);
    String? text;
    try {
      final source = _hasQrCamera
          ? await showDialog<_QrSource>(
              context: context,
              builder: (context) => SimpleDialog(
                title: const Text('Import QR code'),
                children: [
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, _QrSource.camera),
                    child: const Text('Scan QR code'),
                  ),
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, _QrSource.image),
                    child: const Text('Choose QR image'),
                  ),
                ],
              ),
            )
          : _QrSource.image;
      if (mounted) {
        text = await switch (source) {
          _QrSource.camera => scanQrCode(),
          _QrSource.image => pickQrImage(),
          null => Future<String?>.value(),
        };
      }
    } on FormatException catch (error) {
      if (mounted) toast(error.message);
    } catch (_) {
      if (mounted) toast('Could not read the QR code.');
    } finally {
      if (mounted) setState(() => _readingQr = false);
    }
    if (text != null && mounted) await importDialog(initialText: text);
  }

  Future<void> addSubscriptionFromHome() async {
    if (!canImport || vpn.preview) return;
    final result = await showSubscriptionDialog(context);
    if (!mounted || result == null) return;
    await act(() async {
      await vpn.addSubscription(name: result.name, url: result.url);
      if (mounted) toast('Subscription added.');
    });
  }

  Future<void> importDialog({String? initialText}) async {
    if (!canImport) return;
    final result = await showDialog<bool>(
      context: context,
      builder: (_) => ImportDialog(vpn: vpn, initialText: initialText),
    );
    if (result == true && mounted) toast('Import complete.');
  }

  Future<void> profileAction(String choice, VpnProfile p) async {
    if (choice == 'share') {
      await showShareEntry(context, SharedEntry.profile(p));
      return;
    }
    if (choice == 'edit') {
      final saved = await showDialog<bool>(
        context: context,
        builder: (_) => ProfileEditorDialog(vpn: vpn, profile: p),
      );
      if (saved == true && mounted) toast('Profile saved.');
      return;
    }
    if (choice == 'rename') {
      final field = TextEditingController(text: p.name);
      final result = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Rename profile'),
          content: TextField(controller: field, autofocus: true, maxLength: 80),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, field.text),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (result != null) await act(() => vpn.renameProfile(p.id, result));
      // The route animation may retain the field until its reverse transition ends.
      Future<void>.delayed(const Duration(seconds: 1), field.dispose);
      return;
    }
    final export = choice == 'export';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(export ? 'Copy configuration' : 'Delete profile'),
        content: Text(
          export
              ? 'This configuration contains connection keys and passwords. Copy it only if you trust the clipboard destination.'
              : 'Delete “${p.name}”?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(export ? 'Copy' : 'Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (export) {
      await Clipboard.setData(ClipboardData(text: p.exportConfig()));
      if (mounted) toast('Configuration copied.');
    } else {
      await act(() => vpn.deleteProfile(p.id));
    }
  }
}

class ImportDialog extends StatefulWidget {
  const ImportDialog({super.key, required this.vpn, this.initialText});
  final VpnController vpn;
  final String? initialText;
  @override
  State<ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<ImportDialog> {
  late final input = TextEditingController(text: widget.initialText);
  final name = TextEditingController();
  final username = TextEditingController(),
      password = TextEditingController(),
      hostKey = TextEditingController(),
      privateKey = TextEditingController(),
      privateKeyPassphrase = TextEditingController();
  bool advanced = false;
  bool showPasswords = false;
  bool busy = false;
  String? error;

  @override
  void dispose() {
    input.dispose();
    name.dispose();
    username.dispose();
    password.dispose();
    hostKey.dispose();
    privateKey.dispose();
    privateKeyPassphrase.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    setState(() => busy = true);
    try {
      final file = await chooseProfileFile();
      if (!mounted || file == null) return;
      if (isBackupFile(file.name, file.bytes)) {
        await widget.vpn.restoreBackup(file.bytes);
        if (mounted) Navigator.pop(context, true);
        return;
      }
      input.text = profileFileText(file);
      if (name.text.isEmpty && SharedEntry.tryParse(input.text) == null) {
        name.text = file.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
      }
      setState(() => error = null);
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      if (mounted) setState(() => error = 'Could not read this file.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> loadQr(Future<String?> Function() readQr) async {
    setState(() => busy = true);
    try {
      final text = await readQr();
      if (!mounted || text == null) return;
      input.text = text;
      setState(() => error = null);
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      if (mounted) setState(() => error = 'Could not read the QR code.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.vpn.importProfiles(
        input.text,
        name: name.text.trim().isEmpty ? null : name.text.trim(),
        options: ImportOptions(
          username: username.text.trim().isEmpty ? null : username.text.trim(),
          password: password.text.isEmpty ? null : password.text,
          hostKey: hostKey.text.trim().isEmpty ? null : hostKey.text.trim(),
          privateKey: privateKey.text.trim().isEmpty
              ? null
              : privateKey.text.trim(),
          privateKeyPassphrase: privateKeyPassphrase.text.isEmpty
              ? null
              : privateKeyPassphrase.text,
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          if (e is OpenVpnCredentialsRequired ||
              input.text.trim().startsWith('ssh://')) {
            advanced = true;
          }
          error = e
              .toString()
              .replaceFirst('FormatException: ', '')
              .replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(12),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 570),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Import profile',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: busy ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Paste a subscription URL or connection link, or import a configuration file.',
              style: TextStyle(color: muted, fontSize: 12),
            ),
            const SizedBox(height: 23),
            TextField(
              controller: name,
              enabled: !busy,
              maxLength: 80,
              decoration: const InputDecoration(
                labelText: 'Profile name (optional)',
                counterText: '',
                prefixIcon: Icon(Icons.edit_outlined, size: 19),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: input,
              enabled: !busy,
              minLines: 6,
              maxLines: 10,
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                hintText:
                    'vless://…\n[Interface]\nclient\n{ "outbounds": […] }',
              ),
            ),
            const SizedBox(height: 9),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          final data = await Clipboard.getData('text/plain');
                          if (mounted && data != null) {
                            input.text = data.text ?? '';
                          }
                        },
                  icon: const Icon(Icons.content_paste_rounded, size: 16),
                  label: const Text('Paste', style: TextStyle(fontSize: 12)),
                ),
                TextButton.icon(
                  onPressed: busy ? null : pick,
                  icon: const Icon(Icons.upload_file_rounded, size: 17),
                  label: const Text(
                    'Choose file',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
                if (_hasQrCamera)
                  TextButton.icon(
                    onPressed: busy ? null : () => loadQr(scanQrCode),
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 17),
                    label: const Text(
                      'Scan QR code',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                if (_hasQrImagePicker(widget.vpn))
                  TextButton.icon(
                    onPressed: busy ? null : () => loadQr(pickQrImage),
                    icon: const Icon(Icons.image_outlined, size: 17),
                    label: const Text(
                      'Choose QR image',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: busy
                    ? null
                    : () => setState(() => advanced = !advanced),
                icon: Icon(
                  advanced
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 19,
                ),
                label: const Text(
                  'OpenVPN and SSH credentials',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ),
            if (advanced) ...[
              const SizedBox(height: 10),
              const Notice(
                text: 'Enter credentials if your configuration requires them. SSH requires the verified host key from your server administrator.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: username,
                enabled: !busy,
                textDirection: TextDirection.ltr,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'OpenVPN / SSH username',
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: password,
                enabled: !busy,
                textDirection: TextDirection.ltr,
                obscureText: !showPasswords,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'OpenVPN / SSH password',
                  suffixIcon: IconButton(
                    tooltip: showPasswords ? 'Hide password' : 'Show password',
                    onPressed: busy
                        ? null
                        : () => setState(() => showPasswords = !showPasswords),
                    icon: Icon(
                      showPasswords
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: hostKey,
                enabled: !busy,
                textDirection: TextDirection.ltr,
                minLines: 2,
                maxLines: 3,
                enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Verified SSH host key',
                  hintText: 'ssh-ed25519 AAAA…',
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: privateKey,
                enabled: !busy,
                textDirection: TextDirection.ltr,
                minLines: 3,
                maxLines: 6,
                enableSuggestions: false,
                autocorrect: false,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                decoration: const InputDecoration(
                  labelText: 'SSH private key (optional)',
                  hintText: '-----BEGIN OPENSSH PRIVATE KEY-----',
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: privateKeyPassphrase,
                enabled: !busy,
                textDirection: TextDirection.ltr,
                obscureText: !showPasswords,
                enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'SSH key passphrase (optional)',
                ),
              ),
              const SizedBox(height: 16),
            ],
            const Text(
              'Enter one connection link per line.',
              style: TextStyle(fontSize: 11, color: muted),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 15),
                child: Text(
                  error!,
                  style: const TextStyle(
                    color: Color(0xFFB85243),
                    fontSize: 12,
                  ),
                ),
              ),
            const SizedBox(height: 23),
            FilledButton(
              onPressed: busy ? null : submit,
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Add profile'),
            ),
          ],
        ),
      ),
    ),
  );
}

class ProfileEditorDialog extends StatefulWidget {
  const ProfileEditorDialog({
    super.key,
    required this.vpn,
    required this.profile,
  });
  final VpnController vpn;
  final VpnProfile profile;
  @override
  State<ProfileEditorDialog> createState() => _ProfileEditorDialogState();
}

class _ProfileEditorDialogState extends State<ProfileEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _config;
  bool _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.profile.name);
    _config = TextEditingController(text: widget.profile.exportConfig());
  }

  @override
  void dispose() {
    _name.dispose();
    _config.dispose();
    super.dispose();
  }

  void _format() {
    try {
      final value = jsonDecode(_config.text);
      if (value is! Map<String, dynamic>) throw const FormatException();
      _config.text = const JsonEncoder.withIndent('  ').convert(value);
      setState(() => _error = null);
    } catch (_) {
      setState(
        () => _error = 'Invalid JSON. Enter a complete profile configuration.',
      );
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.vpn.updateProfileConfig(
        widget.profile.id,
        _config.text,
        name: _name.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error is FormatException
              ? error.message.toString()
              : 'Could not save the profile.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(12),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Edit profile',
                    style: TextStyle(
                      color: ink,
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close editor',
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, size: 19),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              enabled: !_busy,
              maxLength: 80,
              decoration: const InputDecoration(
                labelText: 'Profile name',
                counterText: '',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _config,
              enabled: !_busy,
              minLines: 10,
              maxLines: 20,
              textDirection: TextDirection.ltr,
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              decoration: const InputDecoration(
                labelText: 'JSON configuration',
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: _busy ? null : _format,
                icon: const Icon(Icons.code_rounded, size: 17),
                label: const Text(
                  'Format JSON',
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ),
            const Notice(
              text: 'This configuration contains connection credentials. Its structure is checked when you save, and the engine validates it before connecting.',
            ),
            if (widget.vpn.subscriptions.any(
              (subscription) =>
                  subscription.profileIds.contains(widget.profile.id),
            )) ...[
              const SizedBox(height: 12),
              const Notice(
                text: 'This profile comes from a subscription. Refreshing it will replace local edits.',
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 14),
              Notice(text: _error!, error: true),
            ],
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 12,
              runSpacing: 10,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save profile'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
