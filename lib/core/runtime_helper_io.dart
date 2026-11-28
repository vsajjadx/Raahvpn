import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'runtime_types.dart';

class WindowsHelperVpnRuntime
    implements VpnRuntime, ProtectionRuntime, ActiveTunnelSwitchRuntime {
  final _events = StreamController<VpnStatus>.broadcast();
  final _pending = <int, Completer<dynamic>>{};
  Process? _process;
  Future<void>? _starting;
  bool _disposed = false;
  int _nextId = 0;
  VpnStatus _status = const VpnStatus(state: 'disconnected');
  @override
  Stream<VpnStatus> get statuses => _events.stream;
  void _publish(VpnStatus status) {
    _status = status;
    if (!_events.isClosed) _events.add(status);
  }

  Future<void> _start() {
    if (_process != null) return Future.value();
    if (_starting != null) return _starting!;
    final future = _spawn();
    _starting = future;
    future.whenComplete(() {
      if (identical(_starting, future)) _starting = null;
    }).ignore();
    return future;
  }

  Future<void> _spawn() async {
    if (_disposed) throw StateError('Native runtime closed');
    final directory = File(Platform.resolvedExecutable).parent.path;
    final path = p.join(directory, 'raah-runtime.exe');
    if (!await File(path).exists()) {
      throw const FormatException(
        'raah-runtime.exe is missing from the app folder.',
      );
    }
    final process = await Process.start(
      path,
      ['serve'],
      workingDirectory: directory,
      runInShell: false,
    );
    if (_disposed) {
      process.kill();
      throw StateError('Native runtime closed');
    }
    _process = process;
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          try {
            final value = jsonDecode(line);
            if (value is! Map) return;
            if (value['event'] == 'status' && value['data'] is Map) {
              _publish(
                VpnStatus.fromMap(
                  Map<Object?, Object?>.from(value['data'] as Map),
                ),
              );
              return;
            }
            final id = value['id'];
            final completer = _pending.remove(id);
            if (completer != null && !completer.isCompleted) {
              if (value['error'] != null) {
                completer.completeError(
                  const FormatException(
                    'The Windows engine operation failed. Check network protection and the configuration.',
                  ),
                );
              } else {
                completer.complete(value['result']);
              }
            }
          } catch (_) {
            _publish(
              const VpnStatus(
                state: 'error',
                message: 'Invalid response from the Windows VPN service.',
              ),
            );
          }
        }, onError: (_) => _failed(process));
    unawaited(process.stderr.drain<void>());
    unawaited(
      process.exitCode.then((_) {
        _failed(process);
      }),
    );
  }

  void _failed(Process process) {
    if (!identical(_process, process)) return;
    _process = null;
    for (final pending in _pending.values) {
      if (!pending.isCompleted) {
        pending.completeError(
          const FormatException(
            'The connection to the Windows VPN service was lost.',
          ),
        );
      }
    }
    _pending.clear();
    if (!_disposed) {
      _publish(
        const VpnStatus(
          state: 'error',
          message: 'The Windows VPN service stopped. Check network protection.',
        ),
      );
    }
  }

  Future<dynamic> _call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {
    await _start();
    if (_disposed) throw StateError('Native runtime closed');
    final id = ++_nextId;
    final pending = Completer<dynamic>();
    _pending[id] = pending;
    try {
      _process!.stdin.writeln(
        jsonEncode({'id': id, 'method': method, 'args': args}),
      );
      await _process!.stdin.flush();
      return await pending.future.timeout(const Duration(seconds: 75));
    } finally {
      _pending.remove(id);
    }
  }

  Map<Object?, Object?> _map(dynamic value) {
    if (value is! Map) {
      throw const FormatException('Invalid response from the VPN engine.');
    }
    return Map<Object?, Object?>.from(value);
  }

  @override
  Future<EngineCapabilities> capabilities() async {
    try {
      return EngineCapabilities.fromMap(_map(await _call('capabilities')));
    } catch (_) {
      return const EngineCapabilities(
        available: false,
        message: 'The native Windows VPN service is missing or unavailable.',
      );
    }
  }

  @override
  Future<VpnStatus> status() async {
    _status = VpnStatus.fromMap(_map(await _call('status')));
    return _status;
  }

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
        await _call(method, {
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
    final next = VpnStatus.fromMap(_map(await _call('disconnect')));
    _publish(next);
    return next;
  }

  @override
  Future<List<InstalledApp>> listApps() async {
    final result = await _call('listApps');
    return (result as List? ?? [])
        .whereType<Map>()
        .map(InstalledApp.fromMap)
        .toList();
  }

  @override
  Future<Map<String, dynamic>> readProtectionStatus() async =>
      Map<String, dynamic>.from(await _call('protectionStatus') as Map);
  @override
  Future<Map<String, dynamic>> setProtection(bool enabled) async =>
      Map<String, dynamic>.from(
        await _call('setProtection', {'enabled': enabled}) as Map,
      );
  @override
  Future<void> openProtectionSettings() async {}
  @override
  Future<void> dispose() async {
    _disposed = true;
    final process = _process;
    if (process != null) {
      await process.stdin.close();
      try {
        await process.exitCode.timeout(const Duration(seconds: 5));
      } catch (_) {
        process.kill();
      }
    }
    for (final request in _pending.values) {
      if (!request.isCompleted) {
        request.completeError(StateError('Runtime closed'));
      }
    }
    _pending.clear();
    await _events.close();
  }
}
