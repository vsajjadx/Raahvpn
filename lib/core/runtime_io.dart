import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'runtime_types.dart';
import 'runtime_web.dart' show PreviewVpnRuntime;
import 'runtime_windows_job.dart';
import 'runtime_helper_io.dart';

const _coreVersion = '1.14.4';

VpnRuntime createVpnRuntime() {
  if (Platform.isAndroid) return AndroidVpnRuntime();
  if (Platform.isWindows) return WindowsHelperVpnRuntime();
  return PreviewVpnRuntime();
}

class AndroidVpnRuntime
    implements
        VpnRuntime,
        ProtectionRuntime,
        QuickSettingsRuntime,
        ActiveTunnelSwitchRuntime {
  AndroidVpnRuntime() {
    _subscription = _nativeEvents.receiveBroadcastStream().listen(
      (dynamic value) {
        if (value is Map) _publish(VpnStatus.fromMap(value));
      },
      onError: (Object _) {
        _publish(
          const VpnStatus(
            state: 'error',
            message: 'The connection to the VPN service was lost. Check the service status.',
          ),
        );
      },
    );
  }

  static const MethodChannel _control = MethodChannel('dev.raah.vpn/control');
  static const EventChannel _nativeEvents = EventChannel('dev.raah.vpn/events');
  final StreamController<VpnStatus> _events =
      StreamController<VpnStatus>.broadcast();
  StreamSubscription<dynamic>? _subscription;
  VpnStatus _current = const VpnStatus(state: 'disconnected');

  @override
  Stream<VpnStatus> get statuses => _events.stream;

  void _publish(VpnStatus status) {
    _current = status;
    if (!_events.isClosed) _events.add(status);
  }

  @override
  Future<void> saveQuickSettingsProfile({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    await _control.invokeMethod<bool>('saveQuickSettingsProfile', {
      'config': config,
      'appsMode': appsMode,
      'packages': packages,
    });
  }

  @override
  Future<void> clearQuickSettingsProfile() async {
    try {
      final cleared = await _control.invokeMethod<bool>(
        'clearQuickSettingsProfile',
      );
      if (cleared == true) return;
    } on MissingPluginException {
      // Older Android hosts do not have a Quick Settings profile.
      return;
    } on PlatformException {
      // Do not let platform exception details reach the UI.
    }
    throw const FormatException(
      'Could not clear the Quick Settings VPN profile.',
    );
  }

  @override
  Future<EngineCapabilities> capabilities() async {
    try {
      final value = await _control.invokeMapMethod<String, dynamic>(
        'capabilities',
      );
      if (value == null) {
        return const EngineCapabilities(
          available: false,
          message: 'The VPN engine did not respond.',
        );
      }
      final result = EngineCapabilities.fromMap(value);
      if (result.available &&
          result.version?.replaceFirst(RegExp(r'^v'), '') != _coreVersion) {
        return const EngineCapabilities(
          available: false,
          message: 'This build requires VPN engine version 1.14.4.',
        );
      }
      return result;
    } on MissingPluginException {
      return const EngineCapabilities(
        available: false,
        message: 'The native VPN engine is missing from this build.',
      );
    } on PlatformException {
      return const EngineCapabilities(
        available: false,
        message: 'The native VPN engine is not ready.',
      );
    }
  }

  @override
  Future<VpnStatus> status() async {
    try {
      final value = await _control.invokeMapMethod<String, dynamic>('status');
      if (value != null) _publish(VpnStatus.fromMap(value));
    } on MissingPluginException {
      _publish(const VpnStatus(state: 'disconnected'));
    } on PlatformException {
      _publish(
        const VpnStatus(
          state: 'error',
          message: 'Could not read the VPN service status.',
        ),
      );
    }
    return _current;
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
    final replacing = method == 'replaceActive';
    if (!replacing) _publish(const VpnStatus(state: 'connecting'));
    VpnStatus failure;
    try {
      final value = await _control.invokeMapMethod<String, dynamic>(method, {
        'config': config,
        'appsMode': appsMode,
        'packages': packages,
      });
      if (value != null) {
        final status = VpnStatus.fromMap(value);
        _publish(status);
        return status;
      }
      failure = const VpnStatus(
        state: 'error',
        message: 'The VPN service did not respond.',
      );
    } on MissingPluginException {
      failure = const VpnStatus(
        state: 'error',
        message: 'The native VPN engine is missing from this build.',
      );
    } on PlatformException catch (error) {
      final denied =
          error.code.toLowerCase().contains('permission') ||
          error.code.toLowerCase().contains('denied');
      failure = VpnStatus(
        state: 'error',
        message: replacing
            ? 'Could not switch the active VPN profile.'
            : denied
            ? 'Allow the system VPN permission request to connect.'
            : 'Could not start the VPN service. Check the configuration and permissions.',
      );
    }
    // The service reports its own state if it accepted a replacement.
    if (!replacing) _publish(failure);
    return failure;
  }

  @override
  Future<VpnStatus> disconnect() async {
    try {
      final value = await _control.invokeMapMethod<String, dynamic>(
        'disconnect',
      );
      _publish(
        value == null
            ? const VpnStatus(state: 'disconnected')
            : VpnStatus.fromMap(value),
      );
    } on MissingPluginException {
      _publish(const VpnStatus(state: 'disconnected'));
    } on PlatformException {
      _publish(
        const VpnStatus(
          state: 'error',
          message: 'Could not confirm the VPN service stopped. Disconnect from system VPN settings.',
        ),
      );
    }
    return _current;
  }

  @override
  Future<List<InstalledApp>> listApps() async {
    try {
      final values = await _control.invokeListMethod<dynamic>('listApps');
      return (values ?? const [])
          .whereType<Map>()
          .map(InstalledApp.fromMap)
          .where((app) => app.id.isNotEmpty)
          .toList(growable: false);
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<Map<String, dynamic>> readProtectionStatus() async =>
      Map<String, dynamic>.from(
        await _control.invokeMapMethod<String, dynamic>('protectionStatus') ??
            {},
      );
  @override
  Future<Map<String, dynamic>> setProtection(bool enabled) async =>
      throw const FormatException(
        'Manage Android network protection in system VPN settings.',
      );
  @override
  Future<void> openProtectionSettings() async =>
      _control.invokeMethod<void>('openVpnSettings');

  @override
  Future<void> dispose() async {
    // The Android foreground service deliberately outlives the UI. Only an
    // explicit disconnect requests that Android tear down the active tunnel.
    await _subscription?.cancel();
    await _events.close();
  }
}

/// Owns one sing-box child process. No connection is simulated: readiness is
/// accepted only from this process's authenticated loopback controller, which
/// sing-box starts after its TUN inbound has initialized.
class WindowsVpnRuntime implements VpnRuntime {
  final StreamController<VpnStatus> _events =
      StreamController<VpnStatus>.broadcast();
  VpnStatus _current = const VpnStatus(state: 'disconnected');
  Process? _process;
  Process? _checkProcess;
  Directory? _runtimeDirectory;
  Future<VpnStatus>? _pendingConnect;
  Future<VpnStatus>? _pendingDisconnect;
  Future<void>? _stopOperation;
  StreamSubscription<String>? _stdoutSubscription;
  StreamSubscription<String>? _stderrSubscription;
  int _attempt = 0;
  bool _disposed = false;
  String? _coreFailure;
  int? _controllerPort;
  String? _controllerSecret;
  Timer? _healthTimer;
  bool _healthCheckRunning = false;
  int _failedHealthChecks = 0;
  bool _stopFailed = false;
  WindowsProcessJob? _job;

  String get _binaryPath =>
      p.join(p.dirname(Platform.resolvedExecutable), 'core', 'sing-box.exe');

  @override
  Stream<VpnStatus> get statuses => _events.stream;

  void _publish(VpnStatus status) {
    _current = status;
    if (!_events.isClosed) _events.add(status);
  }

  @override
  Future<EngineCapabilities> capabilities() async {
    if (!await File(_binaryPath).exists()) {
      return const EngineCapabilities(
        available: false,
        message: 'Place sing-box.exe in the core folder beside the app.',
      );
    }
    try {
      final result = await _runCaptured(_binaryPath, const [
        'version',
      ], timeout: const Duration(seconds: 8));
      final version = RegExp(r'sing-box version\s+(\S+)')
          .firstMatch(result.output)
          ?.group(1)
          ?.replaceFirst(RegExp(r'^v'), '');
      if (result.exitCode != 0 || version != _coreVersion) {
        return EngineCapabilities(
          available: false,
          version: version,
          message: 'This build requires engine version 1.14.4. Install the complete app bundle.',
        );
      }
      return EngineCapabilities(
        available: true,
        version: version,
        message: 'Starting a Windows tunnel requires administrator privileges.',
      );
    } on Object {
      return const EngineCapabilities(
        available: false,
        message: 'Could not run the engine. Check that the bundle is complete and matches your architecture.',
      );
    }
  }

  @override
  Future<VpnStatus> status() async => _current;

  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    // A canceled startup can still be awaiting process creation or an ACL
    // command. Let disconnect fully drain it before another startup owns the
    // shared process/directory fields.
    final disconnection = _pendingDisconnect;
    if (disconnection != null) await disconnection;
    if (_disposed) {
      return const VpnStatus(state: 'error', message: 'The app is closing.');
    }
    if (_current.isConnected) return _current;
    if (_pendingConnect != null) return _pendingConnect!;
    final operation = _connect(config);
    _pendingConnect = operation;
    operation.whenComplete(() {
      if (identical(_pendingConnect, operation)) _pendingConnect = null;
    });
    return operation;
  }

  Future<VpnStatus> _connect(String config) async {
    final token = ++_attempt;
    _coreFailure = null;
    _publish(const VpnStatus(state: 'connecting'));
    try {
      await _stopProcesses();
      if (token != _attempt || _disposed) return _current;
      if (_stopFailed) {
        _coreFailure =
            'Could not confirm the previous engine stopped. Restart the app.';
        throw const _CoreStartFailure();
      }
      final capability = await capabilities();
      if (token != _attempt || _disposed) return _current;
      if (!capability.available) {
        _publish(VpnStatus(state: 'error', message: capability.message));
        return _current;
      }
      _job ??= WindowsProcessJob();

      // Bind only loopback and authenticate with an unpredictable secret.
      // Closing the reservation is required before sing-box can bind it. The
      // secret prevents another local service from impersonating readiness.
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = reservation.port;
      await reservation.close();
      final random = Random.secure();
      final secret = base64UrlEncode(
        List<int>.generate(32, (_) => random.nextInt(256)),
      );
      final value = jsonDecode(config);
      if (value is! Map<String, dynamic>) throw const FormatException();
      final experimental = Map<String, dynamic>.from(
        value['experimental'] is Map ? value['experimental'] as Map : {},
      );
      experimental['clash_api'] = {
        'external_controller': '127.0.0.1:$port',
        'secret': secret,
        'access_control_allow_origin': ['http://127.0.0.1'],
        'access_control_allow_private_network': false,
      };
      value['experimental'] = experimental;

      final support = await getApplicationSupportDirectory();
      final directory = Directory(
        p.join(
          support.path,
          'runtime',
          'session-${DateTime.now().microsecondsSinceEpoch}-${random.nextInt(1 << 30)}',
        ),
      );
      await directory.create(recursive: true);
      if (token != _attempt || _disposed) {
        await directory.delete(recursive: true);
        return _current;
      }
      _runtimeDirectory = directory;
      // The core needs a plaintext config while running. Restrict access to
      // the current Windows token and SYSTEM before any credentials are saved.
      await _restrictDirectory(directory);
      if (token != _attempt || _disposed) return _current;
      final configFile = File(p.join(directory.path, 'config.json'));
      await configFile.writeAsString(jsonEncode(value), flush: true);
      if (token != _attempt || _disposed) return _current;

      final check = await Process.start(
        _binaryPath,
        ['check', '-c', configFile.path],
        workingDirectory: directory.path,
        runInShell: false,
        mode: ProcessStartMode.normal,
      );
      _checkProcess = check;
      _job!.attach(check.pid);
      if (token != _attempt || _disposed) {
        final stopped = await _terminateProcess(check);
        if (stopped && identical(_checkProcess, check)) _checkProcess = null;
        await _captureProcess(check, timeout: const Duration(seconds: 2));
        return _current;
      }
      final checked = await _captureProcess(
        check,
        timeout: const Duration(seconds: 25),
      );
      if (identical(_checkProcess, check)) _checkProcess = null;
      if (token != _attempt || _disposed) return _current;
      if (checked.exitCode != 0) {
        _coreFailure = _safeCoreError(checked.output, validation: true);
        throw const _CoreStartFailure();
      }

      _coreFailure = null;
      final process = await Process.start(
        _binaryPath,
        ['run', '-c', configFile.path],
        workingDirectory: directory.path,
        runInShell: false,
        mode: ProcessStartMode.normal,
      );
      _process = process;
      _job!.attach(process.pid);
      if (token != _attempt || _disposed) {
        final stopped = await _terminateProcess(process);
        if (stopped && identical(_process, process)) _process = null;
        await _captureProcess(process, timeout: const Duration(seconds: 2));
        return _current;
      }
      _controllerPort = port;
      _controllerSecret = secret;
      var exited = false;
      _stdoutSubscription = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(_consumeCoreOutput);
      _stderrSubscription = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(_consumeCoreOutput);
      process.exitCode.then((exitCode) {
        exited = true;
        if (identical(_process, process)) {
          _process = null;
          if (token == _attempt && !_disposed) {
            _healthTimer?.cancel();
            _publish(
              VpnStatus(
                state: 'error',
                message: _coreFailure ?? 'The VPN engine stopped and the tunnel is inactive. Reconnect to try again.',
              ),
            );
            unawaited(_stopProcesses());
          }
        }
      });

      final deadline = DateTime.now().add(const Duration(seconds: 25));
      while (DateTime.now().isBefore(deadline)) {
        if (token != _attempt || _disposed) return _current;
        if (exited) throw const _CoreStartFailure();
        if (await _controllerReady(port, secret)) {
          if (token != _attempt || exited || _disposed) return _current;
          // sing-box has consumed its configuration. This app reconnects to
          // apply changes, so no reload file needs to remain on disk.
          try {
            await configFile.delete();
          } on FileSystemException {
            // A locked file remains protected and is removed on disconnect.
          }
          if (token != _attempt || exited || _disposed) return _current;
          _publish(
            VpnStatus(
              state: 'connected',
              startedAt: DateTime.now().toUtc(),
              message: 'The local tunnel is active. Internet access depends on your server configuration.',
            ),
          );
          _failedHealthChecks = 0;
          _healthTimer?.cancel();
          _healthTimer = Timer.periodic(
            const Duration(seconds: 5),
            (_) => unawaited(_checkHealth(token)),
          );
          return _current;
        }
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      _coreFailure ??= 'The VPN engine was not ready in time.';
      throw const _CoreStartFailure();
    } on Object {
      if (token == _attempt && !_disposed) {
        _publish(
          VpnStatus(
            state: 'error',
            message: _coreFailure ?? 'Could not create the tunnel. Run the app as administrator and check the configuration.',
          ),
        );
      }
      return _current;
    } finally {
      if (!_current.isConnected && token == _attempt) await _stopProcesses();
    }
  }

  Future<void> _restrictDirectory(Directory directory) async {
    final identity = await _runCaptured('powershell.exe', const [
      '-NoLogo',
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      '[System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value',
    ], timeout: const Duration(seconds: 8));
    final sid = identity.output.trim();
    if (identity.exitCode != 0 ||
        !RegExp(r'^S-1-(?:\d+-)*\d+$').hasMatch(sid)) {
      _coreFailure = 'Could not secure the configuration file. Check Windows file permissions.';
      throw const _CoreStartFailure();
    }
    final result = await _runCaptured('icacls.exe', [
      directory.path,
      '/inheritance:r',
      '/grant:r',
      '*$sid:(OI)(CI)F',
      '*S-1-5-18:(OI)(CI)F',
    ], timeout: const Duration(seconds: 8));
    if (result.exitCode != 0) {
      _coreFailure = 'Could not secure the configuration file. Check Windows file permissions.';
      throw const _CoreStartFailure();
    }
  }

  void _consumeCoreOutput(String chunk) {
    // Keep only a fixed category. Raw core logs can include destinations,
    // credentials or parts of an invalid config and never enter UI logs.
    final lower = chunk.toLowerCase();
    if (lower.contains('fatal') ||
        lower.contains('error') ||
        lower.contains('access is denied')) {
      _coreFailure = _safeCoreError(chunk);
    }
  }

  String _safeCoreError(String text, {bool validation = false}) {
    final value = text.toLowerCase();
    if (value.contains('access is denied') ||
        value.contains('permission denied') ||
        value.contains('administrator') ||
        value.contains('elevation')) {
      return 'Run the app as administrator to create the tunnel.';
    }
    if (value.contains('not included') || value.contains('not supported')) {
      return 'This engine is missing the requested feature. Install the complete engine bundle.';
    }
    if (value.contains('wintun') || value.contains('create tun')) {
      return 'Could not create the TUN interface. Check administrator privileges and the network driver.';
    }
    if (validation ||
        value.contains('decode config') ||
        value.contains('unknown field')) {
      return 'The engine rejected the configuration. Check its JSON and protocol version.';
    }
    return 'Could not start the VPN engine. Check the configuration and system permissions.';
  }

  Future<bool> _controllerReady(int port, String secret) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 600)
      ..findProxy = (_) => 'DIRECT';
    try {
      final request = await client
          .getUrl(
            Uri(
              scheme: 'http',
              host: '127.0.0.1',
              port: port,
              path: '/version',
            ),
          )
          .timeout(const Duration(milliseconds: 800));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      final response = await request.close().timeout(
        const Duration(milliseconds: 800),
      );
      if (response.statusCode != HttpStatus.ok) return false;
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(milliseconds: 800));
      final value = jsonDecode(body);
      return value is Map && value['version'] == 'sing-box $_coreVersion';
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _checkHealth(int token) async {
    if (_healthCheckRunning ||
        token != _attempt ||
        !_current.isConnected ||
        _controllerPort == null ||
        _controllerSecret == null) {
      return;
    }
    _healthCheckRunning = true;
    try {
      final healthy = await _controllerReady(
        _controllerPort!,
        _controllerSecret!,
      );
      if (token != _attempt || !_current.isConnected) return;
      _failedHealthChecks = healthy ? 0 : _failedHealthChecks + 1;
      if (_failedHealthChecks >= 3) {
        _publish(
          const VpnStatus(
            state: 'error',
            message: 'The VPN engine stopped responding. Reconnect to restart the tunnel.',
          ),
        );
        await _stopProcesses();
      }
    } finally {
      _healthCheckRunning = false;
    }
  }

  @override
  Future<VpnStatus> disconnect() {
    if (_pendingDisconnect != null) return _pendingDisconnect!;
    final operation = _disconnect();
    _pendingDisconnect = operation;
    operation.whenComplete(() {
      if (identical(_pendingDisconnect, operation)) _pendingDisconnect = null;
    });
    return operation;
  }

  Future<VpnStatus> _disconnect() async {
    final connection = _pendingConnect;
    ++_attempt;
    _publish(const VpnStatus(state: 'disconnecting'));
    await _stopProcesses();
    // Process.start may complete after the first stop took its snapshot.
    // Wait for that obsolete attempt, then clean any late-created resources.
    if (connection != null) await connection;
    if (identical(_pendingConnect, connection)) _pendingConnect = null;
    await _stopProcesses();
    _publish(
      _stopFailed
          ? const VpnStatus(
              state: 'error',
              message: 'Could not confirm the engine stopped. Close the app and check your network.',
            )
          : const VpnStatus(state: 'disconnected'),
    );
    return _current;
  }

  Future<void> _stopProcesses() {
    if (_stopOperation != null) return _stopOperation!;
    final operation = _stopProcessesInner();
    _stopOperation = operation;
    operation.whenComplete(() {
      if (identical(_stopOperation, operation)) _stopOperation = null;
    });
    return operation;
  }

  Future<void> _stopProcessesInner() async {
    _healthTimer?.cancel();
    _healthTimer = null;
    _controllerPort = null;
    _controllerSecret = null;
    final check = _checkProcess;
    final process = _process;
    _checkProcess = null;
    _process = null;
    final checkStopped = check == null || await _terminateProcess(check);
    final processStopped = process == null || await _terminateProcess(process);
    _stopFailed = !checkStopped || !processStopped;
    if (!checkStopped) _checkProcess = check;
    if (!processStopped) _process = process;
    if (_stopFailed) return;
    await _stdoutSubscription?.cancel();
    await _stderrSubscription?.cancel();
    _stdoutSubscription = null;
    _stderrSubscription = null;
    final directory = _runtimeDirectory;
    _runtimeDirectory = null;
    if (directory != null) {
      try {
        if (await directory.exists()) await directory.delete(recursive: true);
      } on FileSystemException {
        // Never log a file path/config. A locked file remains protected by
        // the current-user-only ACL and is retried by normal app cleanup.
      }
    }
  }

  Future<bool> _terminateProcess(Process process) async {
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(seconds: 5));
      return true;
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      try {
        await process.exitCode.timeout(const Duration(seconds: 3));
        return true;
      } on TimeoutException {
        return false;
      }
    }
  }

  @override
  Future<List<InstalledApp>> listApps() async {
    // Windows app traffic must be matched to actual executable paths. The UI
    // accepts an .exe path rather than inventing an incomplete installed list.
    return const [];
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final connection = _pendingConnect;
    ++_attempt;
    await _stopProcesses();
    if (connection != null) await connection;
    _pendingConnect = null;
    await _stopProcesses();
    // Closing the job also terminates a child whose normal termination failed.
    _job?.close();
    _job = null;
    if (_stopFailed) await _stopProcesses();
    await _events.close();
  }
}

class _CoreStartFailure implements Exception {
  const _CoreStartFailure();
}

class _CapturedCommand {
  const _CapturedCommand(this.exitCode, this.output);
  final int exitCode;
  final String output;
}

Future<_CapturedCommand> _runCaptured(
  String command,
  List<String> arguments, {
  required Duration timeout,
}) async {
  final process = await Process.start(command, arguments, runInShell: false);
  return _captureProcess(process, timeout: timeout);
}

Future<_CapturedCommand> _captureProcess(
  Process process, {
  required Duration timeout,
}) async {
  final buffer = StringBuffer();
  var retained = 0;
  void collect(String chunk) {
    const limit = 65536;
    if (retained >= limit) return;
    final count = min(chunk.length, limit - retained);
    buffer.write(chunk.substring(0, count));
    retained += count;
  }

  final stdoutDone = Completer<void>();
  final stderrDone = Completer<void>();
  final stdout = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(
        collect,
        onDone: stdoutDone.complete,
        onError: (Object _) {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
      );
  final stderr = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(
        collect,
        onDone: stderrDone.complete,
        onError: (Object _) {
          if (!stderrDone.isCompleted) stderrDone.complete();
        },
      );
  try {
    final completion = await Future.wait<Object>([
      process.exitCode,
      stdoutDone.future.then<Object>((_) => true),
      stderrDone.future.then<Object>((_) => true),
    ]).timeout(timeout);
    final exitCode = completion.first as int;
    // Both streams must finish before parsing output, especially for the
    // short-lived `version` command.
    return _CapturedCommand(exitCode, buffer.toString());
  } on TimeoutException {
    process.kill();
    rethrow;
  } finally {
    await stdout.cancel();
    await stderr.cancel();
  }
}
