import 'dart:async';

import 'runtime_types.dart';
import 'runtime_host.dart';
import 'host_environment.dart';

VpnRuntime createVpnRuntime() =>
    isDesktopHost ? DesktopHostVpnRuntime() : PreviewVpnRuntime();

/// The browser can edit profiles but cannot create an operating-system VPN.
class PreviewVpnRuntime implements VpnRuntime {
  PreviewVpnRuntime({
    this.message =
        'VPN connections are available in the Android and Windows apps.',
  });

  final String message;
  final StreamController<VpnStatus> _events =
      StreamController<VpnStatus>.broadcast();
  VpnStatus _status = const VpnStatus(state: 'disconnected');

  @override
  Stream<VpnStatus> get statuses => _events.stream;

  @override
  Future<EngineCapabilities> capabilities() async =>
      EngineCapabilities(available: false, message: message);

  @override
  Future<VpnStatus> status() async => _status;

  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    _status = VpnStatus(state: 'error', message: message);
    if (!_events.isClosed) _events.add(_status);
    return _status;
  }

  @override
  Future<VpnStatus> disconnect() async {
    _status = const VpnStatus(state: 'disconnected');
    if (!_events.isClosed) _events.add(_status);
    return _status;
  }

  @override
  Future<List<InstalledApp>> listApps() async => const [];

  @override
  Future<void> dispose() => _events.close();
}
