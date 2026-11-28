import 'dart:async';

/// A local tunnel lifecycle state. Connected does not assert that the remote
/// server is reachable; it means the native tunnel started successfully.
class VpnStatus {
  const VpnStatus({
    required this.state,
    this.message,
    this.startedAt,
    this.externalStart = false,
    this.externalStartId,
    this.trafficBlocked = false,
  });

  final String state;
  final String? message;
  final DateTime? startedAt;
  final bool externalStart;
  final int? externalStartId;
  final bool trafficBlocked;

  bool get isConnected => state == 'connected';
  bool get isConnecting => state == 'connecting';
  bool get isBusy => isConnecting || state == 'disconnecting';

  factory VpnStatus.fromMap(Map<Object?, Object?> value) {
    final state = value['state']?.toString() ?? 'disconnected';
    const accepted = {
      'disconnected',
      'connecting',
      'connected',
      'disconnecting',
      'error',
    };
    final startedAt = value['startedAt'];
    return VpnStatus(
      state: accepted.contains(state) ? state : 'error',
      message: value['message']?.toString(),
      externalStart: value['externalStart'] == true,
      trafficBlocked: value['trafficBlocked'] == true,
      externalStartId: value['externalStartId'] is int
          ? value['externalStartId'] as int
          : null,
      startedAt: startedAt is num
          ? DateTime.fromMillisecondsSinceEpoch(startedAt.toInt(), isUtc: true)
          : DateTime.tryParse(startedAt?.toString() ?? ''),
    );
  }
}

class EngineCapabilities {
  const EngineCapabilities({
    required this.available,
    this.version,
    this.message,
    this.supportsPptp = false,
  });

  final bool available;
  final String? version;
  final String? message;
  final bool supportsPptp;

  factory EngineCapabilities.fromMap(Map<Object?, Object?> value) =>
      EngineCapabilities(
        available: value['available'] == true,
        version: value['version']?.toString(),
        message: value['message']?.toString(),
        supportsPptp: value['supportsPptp'] == true,
      );
}

class InstalledApp {
  const InstalledApp({
    required this.id,
    required this.name,
    this.path,
    this.system = false,
  });

  final String id;
  final String name;
  final String? path;
  final bool system;

  factory InstalledApp.fromMap(Map<Object?, Object?> value) => InstalledApp(
    id: value['id']?.toString() ?? '',
    name: value['name']?.toString() ?? value['id']?.toString() ?? '',
    path: value['path']?.toString(),
    system: value['system'] == true,
  );
}

abstract interface class VpnRuntime {
  Stream<VpnStatus> get statuses;
  Future<EngineCapabilities> capabilities();
  Future<VpnStatus> status();
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  });
  Future<VpnStatus> disconnect();
  Future<List<InstalledApp>> listApps();
  Future<void> dispose();
}

/// Replaces the profile in an active native VPN service.
abstract interface class ActiveTunnelSwitchRuntime {
  Future<VpnStatus> replaceActive({
    required String config,
    required String appsMode,
    required List<String> packages,
  });
}

/// Optional OS protection capability. Ordinary browser previews have no such API.
abstract interface class ProtectionRuntime {
  Future<Map<String, dynamic>> readProtectionStatus();
  Future<Map<String, dynamic>> setProtection(bool enabled);
  Future<void> openProtectionSettings();
}

/// A native Quick Settings tile can connect a stored profile without the UI.
abstract interface class QuickSettingsRuntime {
  Future<void> saveQuickSettingsProfile({
    required String config,
    required String appsMode,
    required List<String> packages,
  });
  Future<void> clearQuickSettingsProfile();
}
