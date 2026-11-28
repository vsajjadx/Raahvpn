import 'dart:async';

import 'host_environment.dart';
import 'runtime_types.dart';

class DesktopHostVpnRuntime
    implements VpnRuntime, ProtectionRuntime, ActiveTunnelSwitchRuntime {
  final _events = StreamController<VpnStatus>.broadcast();
  Timer? _timer;
  bool _polling = false;
  bool _disposed = false;
  DesktopHostVpnRuntime() {
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }
  void _publish(VpnStatus next) {
    if (!_events.isClosed) _events.add(next);
  }

  Future<void> _poll() async {
    if (_polling || _disposed) return;
    _polling = true;
    try {
      _publish(await status());
    } catch (_) {
      _publish(
        const VpnStatus(
          state: 'error',
          message: 'The connection to the Windows app was lost.',
        ),
      );
    } finally {
      _polling = false;
    }
  }

  @override
  Stream<VpnStatus> get statuses => _events.stream;
  Map<Object?, Object?> _map(dynamic value) {
    if (value is! Map) {
      throw const FormatException('Invalid response from the VPN engine.');
    }
    return Map<Object?, Object?>.from(value);
  }

  @override
  Future<EngineCapabilities> capabilities() async =>
      EngineCapabilities.fromMap(_map(await callDesktopHost('capabilities')));
  @override
  Future<VpnStatus> status() async =>
      VpnStatus.fromMap(_map(await callDesktopHost('status')));
  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) => _startTunnel('connect', config, appsMode, packages);

  @override
  Future<VpnStatus> replaceActive({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) => _startTunnel('replaceActive', config, appsMode, packages);

  Future<VpnStatus> _startTunnel(
    String method,
    String config,
    String appsMode,
    List<String> packages,
  ) async {
    final next = VpnStatus.fromMap(
      _map(
        await callDesktopHost(method, {
          'config': config,
          'appsMode': appsMode,
          'packages': packages,
        }),
      ),
    );
    _publish(next);
    return next;
  }

  @override
  Future<VpnStatus> disconnect() async {
    final next = VpnStatus.fromMap(_map(await callDesktopHost('disconnect')));
    _publish(next);
    return next;
  }

  @override
  Future<List<InstalledApp>> listApps() async {
    final value = await callDesktopHost('listApps');
    return (value as List? ?? [])
        .whereType<Map>()
        .map(InstalledApp.fromMap)
        .toList();
  }

  @override
  Future<Map<String, dynamic>> readProtectionStatus() async =>
      Map<String, dynamic>.from(
        await callDesktopHost('protectionStatus') as Map,
      );
  @override
  Future<Map<String, dynamic>> setProtection(bool enabled) async =>
      Map<String, dynamic>.from(
        await callDesktopHost('setProtection', {'enabled': enabled}) as Map,
      );
  @override
  Future<void> openProtectionSettings() async {}
  @override
  Future<void> dispose() async {
    _disposed = true;
    _timer?.cancel();
    await _events.close();
  }
}
