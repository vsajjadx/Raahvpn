import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config_builder.dart';
import 'iran_routing.dart';
import 'latency.dart';
import 'models.dart';
import 'profile_importer.dart';
import 'runtime.dart';
import 'host_environment.dart';
import 'shared_entry.dart';
import 'subscriptions.dart';
import 'subscription_fetcher.dart';

export 'runtime_types.dart';

class VpnController extends ChangeNotifier {
  VpnController({
    VpnRuntime? runtime,
    FlutterSecureStorage? secureStorage,
    Future<SubscriptionResponse> Function(String)? subscriptionFetcher,
    LatencyProbe? latencyProbe,
    Future<String?> Function()? countryProbe,
    Future<ConnectionIdentity?> Function()? connectionIdentityProbe,
    Future<String?> Function()? publicIpProbe,
    this._failoverConfirmationDelay = const Duration(seconds: 1),
    this._liveProbeInterval = const Duration(seconds: 4),
  }) : _runtime = runtime ?? createVpnRuntime(),
       _subscriptionFetcher = subscriptionFetcher ?? fetchSubscription,
       _latencyProbe = latencyProbe ?? probeLatency,
       _connectionIdentityProbe =
           connectionIdentityProbe ??
           (countryProbe == null
               ? probeConnectionIdentity
               : () async =>
                     (countryCode: await countryProbe(), ipAddress: null)),
       _publicIpProbe = publicIpProbe ?? probePublicIp,
       _secureStorage =
           secureStorage ??
           const FlutterSecureStorage(
             aOptions: AndroidOptions(encryptedSharedPreferences: true),
           );

  final LatencyProbe _latencyProbe;
  final Future<ConnectionIdentity?> Function() _connectionIdentityProbe;
  final Future<String?> Function() _publicIpProbe;
  Future<String?> readPublicIp() => _publicIpProbe();
  final Duration _failoverConfirmationDelay;
  Timer? _failoverConfirmation;
  bool _failoverAttempted = false;
  bool _automaticSearch = false;
  final Duration _liveProbeInterval;
  bool _switchFastest = false;
  int _switchModeEpoch = 0;
  bool get switchFastestEnabled => _switchFastest;
  String? _failoverMessage;
  bool get failoverInProgress => _automaticSearch;
  String? get failoverMessage => _failoverMessage;
  int? _countryAttemptEpoch;
  String? _exitCountryCode;
  String? get exitCountryCode => _exitCountryCode;
  String? _exitIpAddress;
  String? get exitIpAddress => _exitIpAddress;
  final Map<String, (VpnProfile, LatencyResult)> _profileLatency = {};
  // Windows has two candidate slots. Android shares three workers with live probes.
  static const int _candidateProbeLimit = 2;
  final Map<String, (VpnProfile, Future<LatencyResult>)> _pendingLatency = {};
  (int, Future<LatencyResult>)? _pendingConnectionLatency;
  LatencyResult? _connectionLatency;
  Timer? _latencyTimer;
  int _latencyEpoch = 0;
  bool _probeForeground = true;
  bool _allowBackgroundFailover = false;
  bool _testingAll = false;
  Completer<void>? _fastestSearch;
  String? _fastestServerMessage;
  bool get testingAllLatency => _testingAll;
  bool get testingFastestServer => _fastestSearch != null;
  String? get fastestServerMessage => _fastestServerMessage;
  LatencyResult? get connectionLatency => _connectionLatency;
  bool get connectionVerified =>
      _status.isConnected && _connectionLatency?.successful == true;
  LatencyResult? profileLatency(String id) {
    final entry = _profileLatency[id];
    if (entry == null) return null;
    return _profiles.any((p) => identical(p, entry.$1)) ? entry.$2 : null;
  }

  Future<LatencyResult> _measure(Map<String, dynamic> args) async {
    try {
      final timeout = args['quick'] == true
          ? const Duration(seconds: 5)
          : const Duration(seconds: 25);
      return await _latencyProbe(args).timeout(timeout);
    } catch (_) {
      return const LatencyResult(
        state: 'failed',
        message: 'The HTTPS delay test failed or timed out.',
      );
    }
  }

  Future<void> testProfileLatency(String id) async {
    final profile = _profiles.where((p) => p.id == id).firstOrNull;
    if (profile != null) await _testIsolatedLatency(profile);
  }

  Future<LatencyResult?> _testIsolatedLatency(
    VpnProfile profile, {
    bool Function()? shouldContinue,
  }) async {
    final id = profile.id;
    while (true) {
      if (_disposed ||
          _status.isBusy ||
          shouldContinue?.call() == false ||
          !_profiles.any((p) => identical(p, profile))) {
        return null;
      }
      final pending = _pendingLatency[id];
      if (pending != null && identical(pending.$1, profile)) {
        return pending.$2;
      }
      if (pending == null && _pendingLatency.length < _candidateProbeLimit) {
        break;
      }
      await Future.any(_pendingLatency.values.map((entry) => entry.$2));
    }
    final completion = Completer<LatencyResult>();
    _pendingLatency[id] = (profile, completion.future);
    _profileLatency[id] = (profile, const LatencyResult(state: 'testing'));
    _notify();
    LatencyResult result;
    try {
      final config = ConfigBuilder.build(
        profile,
        const VpnSettings(),
        platform: defaultTargetPlatform == TargetPlatform.android
            ? 'android'
            : 'windows',
      );
      result = await _measure({'config': jsonEncode(config)});
    } catch (_) {
      result = const LatencyResult(
        state: 'unavailable',
        message:
            'This profile could not be prepared for an isolated delay test.',
      );
    }
    _pendingLatency.remove(id);
    completion.complete(result);
    if (_disposed) return null;
    if (_profiles.any((p) => identical(p, profile))) {
      _profileLatency[id] = (profile, result);
    }
    _notify();
    return result;
  }

  Future<void> testAllLatencies() async {
    if (_testingAll || _disposed || _status.isBusy) return;
    _testingAll = true;
    _notify();
    final ids = _profiles.map((p) => p.id).toList();
    var cursor = 0;
    Future<void> work() async {
      while (!_disposed && _probeForeground && cursor < ids.length) {
        final id = ids[cursor++];
        await testProfileLatency(id);
      }
    }

    try {
      await Future.wait(List.generate(_candidateProbeLimit, (_) => work()));
    } finally {
      _testingAll = false;
      _notify();
    }
  }

  Future<void> connectFastestServer() async {
    stopSwitchFastest();
    await _searchFastestServer();
  }

  Future<void> switchFastestServer() async {
    if (_disposed ||
        !_ready ||
        busy ||
        testingFastestServer ||
        _switchFastest ||
        !_capabilities.available ||
        _profiles.isEmpty) {
      return;
    }
    _switchFastest = true;
    final mode = ++_switchModeEpoch;
    _failoverAttempted = false;
    _failoverMessage = null;
    _notify();
    if (!_status.isConnected) {
      await _searchFastestServer();
      if (mode != _switchModeEpoch) return;
      if (!_status.isConnected && !_status.isConnecting) {
        stopSwitchFastest();
      }
    } else {
      final active = _runningProfile;
      if (active == null) return;
      _scheduleLatency();
      if (_rankedBackups(active).isEmpty) {
        _failoverMessage = 'Measuring backup servers…';
        _notify();
        await _measureCandidates(
          _automaticCandidates(active).toList(),
          () =>
              !_disposed &&
              mode == _switchModeEpoch &&
              _status.isConnected &&
              identical(_runningProfile, active),
        );
      }
      if (mode == _switchModeEpoch &&
          (_failoverMessage == null ||
              _failoverMessage == 'Measuring backup servers…')) {
        _showSwitchReadiness(active);
      }
    }
  }

  void stopSwitchFastest() {
    if (!_switchFastest) return;
    _switchFastest = false;
    ++_switchModeEpoch;
    _failoverAttempted = false;
    _failoverMessage = null;
    _latencyTimer?.cancel();
    _cancelFailoverConfirmation();
    _cancelServerSearch();
    _notify();
  }

  void _showSwitchReadiness(VpnProfile active) {
    _failoverMessage = _rankedBackups(active).isEmpty
        ? 'No measured backup servers are available.'
        : null;
    _notify();
  }

  Future<Map<VpnProfile, LatencyResult>> _measureCandidates(
    List<VpnProfile> candidates,
    bool Function() canMeasure,
  ) async {
    final results = <VpnProfile, LatencyResult>{};
    var cursor = 0;
    Future<void> work() async {
      while (canMeasure() && cursor < candidates.length) {
        final profile = candidates[cursor++];
        final result = await _testIsolatedLatency(
          profile,
          shouldContinue: canMeasure,
        );
        if (result != null) results[profile] = result;
      }
    }

    await Future.wait(List.generate(_candidateProbeLimit, (_) => work()));
    return results;
  }

  Future<void> _searchFastestServer() async {
    if (_disposed || !_ready || busy || testingFastestServer) return;
    if (!_capabilities.available || _profiles.isEmpty) {
      _reportFastest(
        _profiles.isEmpty
            ? 'Import a server before searching for the fastest one.'
            : (_capabilities.message ?? 'The VPN engine is unavailable.'),
        level: 'warning',
      );
      _notify();
      return;
    }

    final search = Completer<void>();
    _fastestSearch = search;
    _fastestServerMessage = 'Testing saved servers…';
    final candidates = List<VpnProfile>.of(_profiles);
    final generation = _generation;
    final wasConnected = _status.isConnected;
    final active = wasConnected ? _runningProfile : null;
    bool ownsSearch() => !_disposed && identical(_fastestSearch, search);
    bool canMeasure() =>
        ownsSearch() &&
        generation == _generation &&
        _status.isConnected == wasConnected &&
        !_status.isBusy &&
        (!wasConnected || identical(active, _runningProfile));
    _notify();

    try {
      final results = <VpnProfile, LatencyResult>{};
      if (canMeasure() && active != null && candidates.contains(active)) {
        final result = await Future.any<LatencyResult?>([
          _testConnectionLatency(),
          search.future.then((_) => null),
        ]);
        if (result != null && result.state != 'unavailable') {
          results[active] = result;
        }
      }

      final measured = await Future.any<Map<VpnProfile, LatencyResult>?>([
        _measureCandidates(
          candidates.where((p) => !results.containsKey(p)).toList(),
          canMeasure,
        ),
        search.future.then((_) => null),
      ]);
      if (!canMeasure() || busy) {
        if (ownsSearch()) _reportFastest('Fastest server search canceled.');
        return;
      }
      if (measured != null) results.addAll(measured);

      VpnProfile? winner;
      var bestDelay = 60001;
      for (final profile in candidates) {
        final result = results[profile];
        if (result?.successful != true ||
            !_profiles.any((p) => identical(p, profile))) {
          continue;
        }
        final delay = result!.milliseconds!;
        if (delay >= 0 &&
            (delay < bestDelay ||
                (delay == bestDelay && identical(profile, active)))) {
          winner = profile;
          bestDelay = delay;
        }
      }
      if (winner == null) {
        _reportFastest(
          'No saved server passed the Real Delay check.',
          level: 'warning',
        );
        return;
      }

      if (!identical(active, winner)) {
        final selectionChanges =
            selectedProfile?.id != winner.id ||
            (wasConnected && active?.id != winner.id);
        await _selectProfile(winner.id);
        if (!ownsSearch()) return;
        if (_generation != generation + (selectionChanges ? 1 : 0)) {
          _reportFastest('Fastest server search canceled.');
          return;
        }
        if (!wasConnected) await _connect();
      }
      if (ownsSearch()) {
        final winnerActive =
            _status.isConnected && connectionProfile?.id == winner.id;
        final winnerStarting =
            _status.isConnecting && selectedProfile?.id == winner.id;
        if (winnerActive || winnerStarting) {
          _reportFastest('${winner.name} was fastest at $bestDelay ms.');
        } else {
          _reportFastest(
            'Could not connect to the fastest server.',
            level: 'warning',
          );
        }
      }
    } catch (_) {
      if (ownsSearch()) {
        _reportFastest(
          'Could not connect to the fastest server.',
          level: 'warning',
        );
      }
    } finally {
      if (ownsSearch()) {
        _fastestSearch = null;
        search.complete();
        if (_status.isConnected && _connectionLatency == null) {
          unawaited(refreshConnectionLatency());
        }
        if (_switchFastest && _status.isConnected && _runningProfile != null) {
          _showSwitchReadiness(_runningProfile!);
        }
        _notify();
      }
    }
  }

  Iterable<VpnProfile> _automaticCandidates(VpnProfile failed) {
    final subscription = _subscriptions
        .where((item) => item.profileIds.contains(failed.id))
        .firstOrNull;
    return _profiles.where((profile) {
      if (profile.id == failed.id ||
          (subscription != null &&
              !subscription.profileIds.contains(profile.id)) ||
          (failed.protocol == 'tor') != (profile.protocol == 'tor')) {
        return false;
      }
      // Keep routing, DNS, and listeners from the user's chosen profile.
      return const ['route', 'dns', 'inbounds', 'services', 'endpoints'].every(
        (key) =>
            jsonEncode(profile.config[key]) == jsonEncode(failed.config[key]),
      );
    });
  }

  List<VpnProfile> _rankedBackups(VpnProfile failed) {
    final delays = <VpnProfile, int>{};
    for (final candidate in _automaticCandidates(failed)) {
      final result = profileLatency(candidate.id);
      if (result?.successful == true) {
        delays[candidate] = result!.milliseconds!;
      }
    }
    return delays.keys.toList()
      ..sort((a, b) => delays[a]!.compareTo(delays[b]!));
  }

  void _reportFastest(String message, {String level = 'info'}) {
    _fastestServerMessage = message;
    _log(message, level: level);
  }

  void _cancelServerSearch() {
    final search = _fastestSearch;
    if (search == null) return;
    _reportFastest('Fastest server search canceled.');
    _fastestSearch = null;
    search.complete();
  }

  bool get _monitorSwitchMode =>
      _switchFastest &&
      (_probeForeground ||
          _allowBackgroundFailover ||
          desktopHost ||
          defaultTargetPlatform == TargetPlatform.windows);

  bool get _autoFailoverAllowed =>
      _ready &&
      !_disposed &&
      _monitorSwitchMode &&
      _capabilities.available &&
      _protection['latched'] != true;

  Future<void> refreshConnectionLatency() async {
    if ((!_probeForeground && !_monitorSwitchMode) || testingFastestServer) {
      return;
    }
    final epoch = _latencyEpoch;
    final result = await _testConnectionLatency();
    final profile = _runningProfile;
    if (result?.state != 'failed' ||
        profile == null ||
        _failoverConfirmation != null ||
        !_canConfirmFailure(profile, epoch, _generation)) {
      return;
    }
    final generation = _generation;
    _failoverConfirmation = Timer(_failoverConfirmationDelay, () {
      unawaited(_confirmFailure(profile, epoch, generation));
    });
  }

  bool _canConfirmFailure(VpnProfile profile, int epoch, int generation) =>
      _autoFailoverAllowed &&
      _wantConnection &&
      _status.isConnected &&
      !_failoverAttempted &&
      !_automaticSearch &&
      !busy &&
      !testingFastestServer &&
      identical(profile, _runningProfile) &&
      epoch == _latencyEpoch &&
      generation == _generation;

  Future<void> _confirmFailure(
    VpnProfile profile,
    int epoch,
    int generation,
  ) async {
    final confirmation = _failoverConfirmation;
    try {
      if (!_canConfirmFailure(profile, epoch, generation)) return;
      final result = await _testConnectionLatency();
      if (result?.state != 'failed' ||
          !_canConfirmFailure(profile, epoch, generation)) {
        return;
      }
      await _switchToBackup(profile);
    } finally {
      if (identical(_failoverConfirmation, confirmation)) {
        _failoverConfirmation = null;
      }
    }
  }

  Future<void> _switchToBackup(VpnProfile failed) async {
    if (!_autoFailoverAllowed || _automaticSearch || _failoverAttempted) return;
    final mode = _switchModeEpoch;
    var generation = _generation;
    bool canSwitch() =>
        _autoFailoverAllowed &&
        mode == _switchModeEpoch &&
        generation == _generation;
    _failoverAttempted = true;
    _automaticSearch = true;
    _failoverMessage = 'Switching to a backup server…';
    _notify();
    try {
      await refreshProtection();
      if (!canSwitch()) return;
      final candidates = _rankedBackups(failed);
      if (candidates.isEmpty) {
        _failoverMessage = 'No measured backup servers are available.';
        return;
      }
      _discardMeasuredDelay(failed);
      for (final candidate in candidates) {
        if (!canSwitch() || busy) return;
        if (!_profiles.any((profile) => identical(profile, candidate))) {
          continue;
        }
        try {
          final wasConnected = _status.isConnected;
          final selectionChanges =
              _selectedId != candidate.id ||
              (wasConnected && _runningProfile?.id != candidate.id);
          final expectedGeneration = generation + (selectionChanges ? 1 : 0);
          await _selectProfile(candidate.id);
          if (_generation != expectedGeneration) return;
          generation = expectedGeneration;
          if (!canSwitch()) return;
          if (!wasConnected) {
            await _connect();
            if (_generation != generation + 1) return;
            ++generation;
          }
          if (!canSwitch()) return;
          if ((_status.isConnected || _status.isConnecting) &&
              connectionProfile?.id == candidate.id) {
            _failoverAttempted = false;
            _failoverMessage = _status.isConnected
                ? 'Switched to ${candidate.name}.'
                : 'Switching to ${candidate.name}…';
            _log(_failoverMessage!);
            return;
          }
        } catch (_) {
          if (!canSwitch()) return;
        }
        _discardMeasuredDelay(candidate);
      }
      _failoverMessage = 'Could not connect to a measured backup server.';
      _log(_failoverMessage!, level: 'warning');
    } finally {
      _automaticSearch = false;
      if (mode == _switchModeEpoch && _protection['latched'] == true) {
        _failoverMessage = 'Network protection is blocking a server switch.';
      }
      _notify();
    }
  }

  void _discardMeasuredDelay(VpnProfile profile) {
    if (profileLatency(profile.id)?.successful == true) {
      _profileLatency[profile.id] = (
        profile,
        const LatencyResult(state: 'failed'),
      );
    }
  }

  void _cancelFailoverConfirmation() {
    _failoverConfirmation?.cancel();
    _failoverConfirmation = null;
  }

  Future<LatencyResult?> _testConnectionLatency() async {
    if (_disposed || !_status.isConnected) return null;
    final epoch = _latencyEpoch;
    final pending = _pendingConnectionLatency;
    if (pending != null && pending.$1 == epoch) {
      final result = await pending.$2;
      return !_disposed && epoch == _latencyEpoch && _status.isConnected
          ? result
          : null;
    }
    final completion = Completer<LatencyResult>();
    _pendingConnectionLatency = (epoch, completion.future);
    _connectionLatency = const LatencyResult(state: 'testing');
    _notify();
    final result = await _measure({
      'connected': true,
      if (_switchFastest) 'quick': true,
    });
    if (_pendingConnectionLatency?.$2 == completion.future) {
      _pendingConnectionLatency = null;
    }
    completion.complete(result);
    if (_disposed || epoch != _latencyEpoch || !_status.isConnected) {
      return null;
    }
    _connectionLatency = result;
    if (result.successful) {
      _failoverAttempted = false;
      _cancelFailoverConfirmation();
    } else if (result.state == 'unavailable') {
      _cancelFailoverConfirmation();
    }
    _log(
      result.successful
          ? 'HTTPS through the selected VPN outbound: ${result.milliseconds} ms.'
          : (result.message ??
                'The VPN tunnel is active, but the HTTPS check failed.'),
      level: result.successful ? 'info' : 'warning',
    );
    _notify();
    if (result.successful) unawaited(_findExitIdentity(epoch));
    return result;
  }

  Future<void> _findExitIdentity(int epoch) async {
    if (_countryAttemptEpoch == epoch) return;
    _countryAttemptEpoch = epoch;
    final ConnectionIdentity? identity;
    try {
      identity = await _connectionIdentityProbe().timeout(
        const Duration(seconds: 9),
      );
    } catch (_) {
      return;
    }
    if (_disposed ||
        epoch != _latencyEpoch ||
        !_status.isConnected ||
        identity == null) {
      return;
    }
    final country = identity.countryCode;
    if (country != null && RegExp(r'^[A-Z]{2}$').hasMatch(country)) {
      _exitCountryCode = country;
    }
    _exitIpAddress = identity.ipAddress;
    _notify();
  }

  void setProbeForeground(bool active, {bool allowBackgroundFailover = false}) {
    final wasMonitoring = _monitorSwitchMode;
    _probeForeground = active;
    _allowBackgroundFailover = allowBackgroundFailover;
    if (!_monitorSwitchMode) {
      _latencyTimer?.cancel();
      _cancelFailoverConfirmation();
    } else if (!wasMonitoring && _status.isConnected) {
      _scheduleLatency();
    }
    if (active && _status.isConnected && _connectionLatency == null) {
      unawaited(refreshConnectionLatency());
    }
  }

  void _scheduleLatency() {
    _latencyTimer?.cancel();
    if (_disposed) return;
    unawaited(refreshConnectionLatency());
    _scheduleNextLatency();
  }

  void _scheduleNextLatency() {
    if (_disposed || !_monitorSwitchMode || !_status.isConnected) return;
    _latencyTimer = Timer(_liveProbeInterval, () {
      unawaited(refreshConnectionLatency());
      _scheduleNextLatency();
    });
  }

  final VpnRuntime _runtime;
  final Future<SubscriptionResponse> Function(String) _subscriptionFetcher;
  List<VpnSubscription> _subscriptions = [];
  bool _subscriptionsBusy = false;
  Map<String, dynamic> _protection = {
    'supported': false,
    'enabled': false,
    'canToggle': false,
  };
  final FlutterSecureStorage _secureStorage;
  StreamSubscription<VpnStatus>? _subscription;
  SharedPreferences? _preferences;
  List<VpnProfile> _profiles = [];
  VpnProfile? _runningProfile;
  VpnSettings _settings = const VpnSettings();
  IranRouting? _iranRouting;
  String? _selectedId;
  VpnStatus _status = const VpnStatus(state: 'disconnected');
  EngineCapabilities _capabilities = const EngineCapabilities(
    available: false,
    message: 'Checking the VPN engine…',
  );
  final List<LogEntry> _logs = [];
  bool _ready = false, _busy = false, _storageReady = false, _disposed = false;
  bool _wantConnection = false;
  int _externalStartId = 0;
  int _closedExternalStartId = 0;
  int _generation = 0;
  Future<void>? _disconnectOperation;
  int? _switchGeneration;
  String? _bootError;

  List<VpnProfile> get profiles => List.unmodifiable(_profiles);
  VpnProfile? get selectedProfile =>
      _profiles.where((p) => p.id == _selectedId).firstOrNull;
  VpnProfile? get connectionProfile => _status.isConnected
      ? _runningProfile ?? selectedProfile
      : selectedProfile;
  VpnSubscription? get selectedSubscription => _subscriptions
      .where((subscription) => subscription.profileIds.contains(_selectedId))
      .firstOrNull;
  VpnSettings get settings => _settings;
  VpnStatus get status => _status;
  EngineCapabilities get capabilities => _capabilities;
  List<LogEntry> get logs => List.unmodifiable(_logs.reversed);
  bool get ready => _ready;
  bool get busy => _busy || _status.isBusy || _subscriptionsBusy;
  bool get preview => kIsWeb && !isDesktopHost;
  bool get desktopHost => isDesktopHost;
  List<VpnSubscription> get subscriptions => List.unmodifiable(_subscriptions);
  bool get subscriptionsBusy => _subscriptionsBusy;
  Map<String, dynamic> get protection => Map.unmodifiable(_protection);
  String? get bootError => _bootError;

  Future<void> initialize() async {
    if (_ready || _busy) return;
    _busy = true;
    _subscription = _runtime.statuses.listen(
      _onRuntimeStatus,
      onError: (_) {
        _onStatus(
          const VpnStatus(
            state: 'error',
            message: 'VPN status updates stopped.',
          ),
        );
      },
    );
    try {
      _preferences = await SharedPreferences.getInstance();
      final settingsText = await _readSetting('raah.settings.v1');
      if (settingsText != null) {
        _settings = VpnSettings.fromJson(
          Map<String, dynamic>.from(jsonDecode(settingsText) as Map),
        );
      }
      _selectedId = await _readSetting('raah.selected.v1');
      if (!preview) {
        final vault = await _readSecret('raah.vault.v2');
        final dynamic decoded = vault == null ? null : jsonDecode(vault);
        if (decoded != null && decoded is! Map) {
          throw const FormatException('Invalid secure storage data.');
        }
        if (decoded is Map) {
          _subscriptions = (decoded['subscriptions'] as List? ?? [])
              .map(
                (v) => VpnSubscription.fromJson(
                  Map<String, dynamic>.from(v as Map),
                ),
              )
              .toList();
        }
        final text = decoded is Map
            ? jsonEncode(decoded['profiles'] ?? [])
            : await _readSecret('raah.profiles.v1');
        if (text != null) {
          final list = jsonDecode(text);
          if (list is! List) {
            throw const FormatException('Invalid saved profile data.');
          }
          _profiles = list
              .map(
                (p) => VpnProfile.fromJson(Map<String, dynamic>.from(p as Map)),
              )
              .toList();
        }
      }
      _storageReady = true;
      if (selectedProfile == null) _selectedId = _profiles.firstOrNull?.id;
      _log(
        preview
            ? 'Browser preview: profiles are kept in memory until you close this page.'
            : 'Profiles loaded from secure storage.',
      );
    } catch (_) {
      _bootError = 'Saved data could not be read. Saving is disabled to protect your existing data.';
      _log(_bootError!, level: 'error');
    }
    if (_settings.bypassIran) {
      try {
        _iranRouting = await IranRouting.load();
      } catch (_) {
        _log(
          'The bundled Iranian routing rules could not be loaded.',
          level: 'error',
        );
      }
    }
    try {
      _capabilities = await _runtime.capabilities();
      _status = await _runtime.status();
      if (_status.isConnected) _runningProfile = selectedProfile;
      _externalStartId = _status.externalStartId ?? _externalStartId;
      _wantConnection = _status.isConnected || _status.isConnecting;
    } catch (_) {
      _capabilities = const EngineCapabilities(
        available: false,
        message: 'The native VPN engine is unavailable.',
      );
    }
    await refreshProtection();
    if (_storageReady) await _saveQuickSettingsProfile();
    _ready = true;
    _busy = false;
    if (_status.isConnected) _scheduleLatency();
    _notify();
  }

  Future<int> importProfiles(
    String text, {
    String? name,
    ImportOptions options = const ImportOptions(),
  }) async {
    _assertEditable(allowConnected: true);
    final shared = SharedEntry.tryParse(text);
    if (shared case SharedEntry(
      name: final sharedName,
      subscriptionUrl: final String url,
    )) {
      final label = name?.trim().isNotEmpty == true ? name!.trim() : sharedName;
      await addSubscription(name: label, url: url);
      return _subscriptions.last.profileIds.length;
    }
    final uri = Uri.tryParse(text.trim());
    // A URL with a subscription path/query is not an HTTPS proxy endpoint.
    if (uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        !RegExp(r'\s').hasMatch(text.trim()) &&
        ((uri.path.isNotEmpty && uri.path != '/') ||
            uri.queryParameters.keys.any((key) => key != 'sni') ||
            (!uri.hasPort && uri.query.isEmpty))) {
      final url = validateSubscriptionUrl(text.trim()).toString();
      final label = name?.trim().isNotEmpty == true
          ? name!.trim()
          : subscriptionDisplayName(uri);
      await addSubscription(name: label, url: url);
      return _subscriptions.last.profileIds.length;
    }
    final imported = ProfileImporter.parse(text, name: name, options: options);
    final updated = [..._profiles, ...imported];
    if (updated.length > 512) {
      throw const FormatException('You can save up to 512 profiles.');
    }
    _busy = true;
    _notify();
    try {
      await _saveProfiles(updated);
      _profiles = updated;
      _selectedId ??= imported.first.id;
      await _saveSetting('raah.selected.v1', _selectedId!);
      await _saveQuickSettingsProfile();
      _log('Imported ${imported.length} profile(s).');
      return imported.length;
    } finally {
      _busy = false;
      _notify();
    }
  }

  Future<void> saveProfile(VpnProfile profile) async {
    _assertEditable();
    final updated = [..._profiles];
    final index = updated.indexWhere((p) => p.id == profile.id);
    if (index < 0) {
      updated.add(profile);
    } else {
      if (jsonEncode(updated[index].config) != jsonEncode(profile.config)) {
        await _clearQuickSettingsProfile();
      }
      updated[index] = profile;
    }
    await _saveProfiles(updated);
    _profiles = updated;
    _selectedId ??= profile.id;
    await _saveQuickSettingsProfile();
    _notify();
  }

  Future<void> updateProfileConfig(
    String id,
    String config, {
    String? name,
  }) async {
    _assertEditable();
    final original = _profiles.where((p) => p.id == id).firstOrNull;
    if (original == null) throw const FormatException('Profile not found.');
    final validated = ProfileImporter.validateConfig(
      config,
      original: original,
      name: name,
    );
    await saveProfile(validated);
    _log('Profile saved. The engine will validate it before connecting.');
  }

  Future<void> renameProfile(String id, String name) async {
    if (name.trim().isEmpty) {
      throw const FormatException('Enter a profile name.');
    }
    final profile = _profiles.where((p) => p.id == id).firstOrNull;
    if (profile == null) throw const FormatException('Profile not found.');
    await saveProfile(profile.copyWith(name: name.trim()));
  }

  Future<void> deleteProfile(String id) async {
    _assertEditable();
    final updated = _profiles.where((p) => p.id != id).toList();
    if (updated.length == _profiles.length) return;
    await _clearQuickSettingsProfile();
    await _saveProfiles(updated);
    _profiles = updated;
    if (_selectedId == id) {
      _selectedId = updated.firstOrNull?.id;
      if (_selectedId == null) {
        await _removeSetting('raah.selected.v1');
      } else {
        await _saveSetting('raah.selected.v1', _selectedId!);
      }
    }
    _log('Profile deleted.');
    await _saveQuickSettingsProfile();
    _notify();
  }

  Future<void> selectProfile(String id) async {
    _assertEditable(allowConnected: true);
    stopSwitchFastest();
    await _selectProfile(id);
  }

  Future<void> _selectProfile(String id) async {
    _assertEditable(allowConnected: true);
    final profile = _profiles.where((p) => p.id == id).firstOrNull;
    if (profile == null) throw const FormatException('Profile not found.');
    if (_selectedId == id &&
        (!_status.isConnected || _runningProfile?.id == id)) {
      return;
    }
    final config = _status.isConnected ? _configuration(profile) : null;
    final generation = ++_generation;
    _busy = true;
    _notify();
    try {
      await _clearQuickSettingsProfile();
      if (generation != _generation || _disposed) return;
      await _saveSetting('raah.selected.v1', id);
      if (_disposed) return;
      _selectedId = id;
      if (config != null && generation == _generation) {
        await _replaceActiveTunnel(profile, config, generation);
      } else if (generation == _generation) {
        await _saveQuickSettingsProfile();
      }
    } finally {
      if (generation == _generation) _busy = false;
      _notify();
    }
  }

  Future<void> updateSettings(VpnSettings settings) async {
    _assertEditable();
    if (_protection['enabled'] == true &&
        _protection['mode'] == 'wfp' &&
        settings.usesDirectRouting) {
      throw const FormatException(
        'Turn off persistent Windows network protection before using direct routing.',
      );
    }
    if (settings.dns == DnsProvider.custom) {
      final uri = Uri.tryParse(settings.customDns);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
        throw const FormatException('Enter a valid HTTPS DNS URL.');
      }
    }
    if (settings.mtu < 1280 || settings.mtu > 9000) {
      throw const FormatException('MTU must be between 1280 and 9000.');
    }
    if (settings.bypassIran && _iranRouting == null) {
      try {
        _iranRouting = await IranRouting.load();
      } catch (_) {
        throw const FormatException(
          'The bundled Iranian routing rules could not be loaded.',
        );
      }
      _assertEditable();
    }
    await _clearQuickSettingsProfile();
    await _saveSetting('raah.settings.v1', jsonEncode(settings.toJson()));
    _settings = settings;
    await _saveQuickSettingsProfile();
    _log('Settings saved.');
    _notify();
  }

  Future<void> connect() {
    if (busy || _status.isConnected) return Future.value();
    stopSwitchFastest();
    return _connect();
  }

  Future<void> _connect() async {
    if (busy || _status.isConnected) return;
    if (!_capabilities.available) {
      _onStatus(
        VpnStatus(
          state: 'error',
          message: _capabilities.message ?? 'The VPN engine is unavailable.',
        ),
      );
      return;
    }
    final profile = selectedProfile;
    if (profile == null) {
      _onStatus(
        const VpnStatus(
          state: 'error',
          message: 'Import and select a profile first.',
        ),
      );
      return;
    }
    final generation = ++_generation;
    _busy = true;
    _notify();
    try {
      await _startTunnel(profile, _configuration(profile), generation);
    } on FormatException catch (error) {
      _startFailure(generation, error.message.toString());
    } catch (_) {
      _startFailure(generation);
    } finally {
      if (generation == _generation) {
        _busy = false;
        _notify();
      }
    }
  }

  String _configuration(VpnProfile profile) {
    final android = defaultTargetPlatform == TargetPlatform.android;
    if (profile.protocol == 'pptp' && !android && !_capabilities.supportsPptp) {
      throw const FormatException('The Windows PPTP adapter is unavailable.');
    }
    return jsonEncode(
      ConfigBuilder.build(
        profile,
        _settings,
        iranRouting: _iranRouting,
        platform: android ? 'android' : 'windows',
      ),
    );
  }

  Future<void> _startTunnel(
    VpnProfile profile,
    String config,
    int generation, {
    ActiveTunnelSwitchRuntime? switchRuntime,
  }) async {
    final previous = switchRuntime == null ? null : _runningProfile;
    _wantConnection = true;
    if (profile.advanced) {
      _log(
        'Advanced profile: its DNS settings and routing rules may take priority over app settings.',
      );
    }
    _onStatus(
      VpnStatus(
        state: 'connecting',
        message: switchRuntime == null
            ? 'Starting the tunnel…'
            : 'Switching server…',
      ),
    );
    try {
      final start = switchRuntime?.replaceActive ?? _runtime.connect;
      var next = await start(
        config: config,
        appsMode: _settings.routingMode.name,
        packages: profile.protocol == 'pptp'
            ? const []
            : _settings.apps.map((a) => a.id).toList(),
      );
      if (generation != _generation || _disposed) return;
      if (next.state == 'error') {
        final observed = await _observeRuntimeStatus();
        if (generation != _generation || _disposed) return;
        if (previous != null && observed?.isConnected == true) {
          _runningProfile = previous;
          _log(
            next.message ?? 'Could not switch the active VPN profile.',
            level: 'warning',
          );
          _onStatus(observed!);
          return;
        }
        if (observed?.trafficBlocked == true) next = observed!;
      }
      _wantConnection = next.isConnected || next.isConnecting;
      if (next.isConnected) _runningProfile = profile;
      _onStatus(next);
    } on FormatException catch (error) {
      await _recoverStartFailure(generation, previous, error.message.toString());
    } catch (_) {
      await _recoverStartFailure(generation, previous);
    }
  }

  Future<VpnStatus?> _observeRuntimeStatus() async {
    try {
      return await _runtime.status().timeout(const Duration(seconds: 2));
    } catch (_) {
      return null;
    }
  }

  Future<void> _recoverStartFailure(
    int generation,
    VpnProfile? previous, [
    String? message,
  ]) async {
    final observed = await _observeRuntimeStatus();
    if (generation != _generation || _disposed) return;
    if (previous != null && observed?.isConnected == true) {
      _runningProfile = previous;
      _log(message ?? 'Could not switch the active VPN profile.', level: 'warning');
      _onStatus(observed!);
    } else {
      _startFailure(generation, message, observed?.trafficBlocked);
    }
  }

  void _startFailure(int generation, [String? message, bool? trafficBlocked]) {
    if (generation != _generation || _disposed) return;
    _wantConnection = false;
    _onStatus(
      VpnStatus(
        state: 'error',
        trafficBlocked: trafficBlocked ?? _status.trafficBlocked,
        message: message ?? 'Could not start the tunnel. Check the VPN engine and system permissions.',
      ),
    );
  }

  Future<void> _replaceActiveTunnel(
    VpnProfile profile,
    String config,
    int generation,
  ) async {
    _switchGeneration = generation;
    try {
      if (_runtime case final ActiveTunnelSwitchRuntime runtime) {
        await _startTunnel(profile, config, generation, switchRuntime: runtime);
      } else if (await _stopTunnel(generation, switching: true) &&
          generation == _generation &&
          !_disposed) {
        await _startTunnel(profile, config, generation);
      }
    } finally {
      if (_switchGeneration == generation) _switchGeneration = null;
    }
  }

  Future<void> disconnect() {
    if (_disconnectOperation != null) return _disconnectOperation!;
    final operation = _disconnect();
    _disconnectOperation = operation;
    operation.whenComplete(() {
      if (identical(_disconnectOperation, operation)) {
        _disconnectOperation = null;
      }
    });
    return operation;
  }

  Future<void> _disconnect() async {
    stopSwitchFastest();
    _cancelServerSearch();
    _cancelFailoverConfirmation();
    final generation = ++_generation;
    _busy = true;
    try {
      await _stopTunnel(generation);
    } finally {
      if (generation == _generation) {
        _busy = false;
        _notify();
      }
    }
  }

  Future<bool> _stopTunnel(int generation, {bool switching = false}) async {
    _closedExternalStartId = _externalStartId;
    _wantConnection = false;
    final trafficWasBlocked = _status.trafficBlocked;
    _onStatus(
      VpnStatus(
        state: 'disconnecting',
        message: switching ? 'Switching server…' : 'Stopping the tunnel…',
      ),
    );
    final stopFailure = VpnStatus(
      state: 'error',
      trafficBlocked: trafficWasBlocked,
      message:
          'Could not confirm the tunnel stopped. Check the system VPN status.',
    );
    VpnStatus next;
    try {
      next = await _runtime.disconnect();
      // Android acknowledges a request before its service closes the TUN.
      final timer = Stopwatch()..start();
      while (next.state == 'disconnecting' &&
          generation == _generation &&
          !_disposed &&
          timer.elapsed < const Duration(seconds: 8)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (generation != _generation || _disposed) return false;
        next = await _runtime.status().timeout(const Duration(seconds: 2));
      }
      if (next.isBusy || next.isConnected) next = stopFailure;
    } catch (_) {
      next = stopFailure;
    }
    if (generation != _generation || _disposed) return false;
    _onStatus(next);
    return next.state == 'disconnected';
  }

  Future<List<InstalledApp>> listApps() => _runtime.listApps();

  void clearLogs() {
    _logs.clear();
    _notify();
  }

  Future<void> refreshCapabilities() async {
    _capabilities = await _runtime.capabilities();
    _notify();
  }

  void _assertEditable({bool allowConnected = false}) {
    if (!_ready || !_storageReady) {
      throw const FormatException('Storage is not ready.');
    }
    if (_status.isConnected && !allowConnected) {
      throw const FormatException(
        'Disconnect before changing profiles or routing rules.',
      );
    }
    if (busy) {
      throw const FormatException('An operation is already in progress.');
    }
  }

  Future<String?> _readSetting(String key) async => desktopHost
      ? await _readSecret('raah.setting.$key')
      : _preferences?.getString(key);
  Future<void> _saveSetting(String key, String value) async {
    if (desktopHost) {
      await callDesktopHost('secureWrite', {
        'key': 'raah.setting.$key',
        'value': value,
      });
    } else {
      await _preferences?.setString(key, value);
    }
  }

  Future<void> _removeSetting(String key) async {
    if (desktopHost) {
      await callDesktopHost('secureWrite', {
        'key': 'raah.setting.$key',
        'value': null,
      });
    } else {
      await _preferences?.remove(key);
    }
  }

  Future<String?> _readSecret(String key) async {
    if (desktopHost) {
      return await callDesktopHost('secureRead', {'key': key}) as String?;
    }
    return _secureStorage.read(key: key);
  }

  Future<void> _saveVault(
    List<VpnProfile> profiles,
    List<VpnSubscription> subscriptions,
  ) async {
    if (preview) return;
    final value = jsonEncode({
      'profiles': profiles.map((p) => p.toJson()).toList(),
      'subscriptions': subscriptions.map((v) => v.toJson()).toList(),
    });
    if (utf8.encode(value).length > 8 * 1024 * 1024) {
      throw const FormatException('Secure storage exceeds the 8 MB limit.');
    }
    if (desktopHost) {
      await callDesktopHost('secureWrite', {
        'key': 'raah.vault.v2',
        'value': value,
      });
    } else {
      await _secureStorage.write(key: 'raah.vault.v2', value: value);
    }
  }

  Future<void> _saveProfiles(List<VpnProfile> profiles) =>
      _saveVault(profiles, _subscriptions);

  Future<void> refreshProtection() async {
    if (_runtime case final ProtectionRuntime runtime) {
      try {
        final result = await runtime.readProtectionStatus();
        final android = result['androidNative'] == true;
        _protection = {
          ...result,
          'supported':
              result['supported'] == true || result['supportsAlwaysOn'] == true,
          'canToggle': !android && result['supported'] == true,
          'enabled':
              result['enabled'] == true || result['lockdownEnabled'] == true,
          'mode': android ? 'android' : result['mode'] ?? 'wfp',
        };
      } catch (_) {
        _protection = {
          'supported': false,
          'enabled': false,
          'canToggle': false,
          'statusAvailable': false,
          'message': 'Could not read system network protection status.',
        };
      }
    }
    _notify();
  }

  Future<void> setProtection(bool enabled) async {
    if (_runtime case final ProtectionRuntime runtime) {
      if (enabled) {
        if (_status.isConnected ||
            _status.isConnecting ||
            _status.state == 'disconnecting') {
          throw const FormatException(
            'Disconnect, turn on network protection, then reconnect.',
          );
        }
        if (_settings.usesDirectRouting) {
          throw const FormatException(
            'Select All apps and turn off local network access and Iranian traffic bypass before enabling protection.',
          );
        }
      }
      await runtime.setProtection(enabled);
      await refreshProtection();
      _log(
        enabled
            ? 'Persistent network protection enabled.'
            : 'Persistent network protection disabled.',
      );
      _notify();
    } else {
      throw const FormatException(
        'System network protection is unavailable here.',
      );
    }
  }

  Future<void> openProtectionSettings() async {
    if (_runtime case final ProtectionRuntime runtime) {
      await runtime.openProtectionSettings();
      return;
    }
    throw const FormatException(
      'System network protection settings are unavailable here.',
    );
  }

  String exportDiagnostics() => const JsonEncoder.withIndent('  ').convert({
    'appVersion': '0.3.32',
    'platform': preview
        ? 'browser'
        : desktopHost
        ? 'windows-host'
        : defaultTargetPlatform.name,
    'coreVersion': _capabilities.version,
    'engineAvailable': _capabilities.available,
    'tunnelState': _status.state,
    'protection': {
      for (final key in [
        'supported',
        'enabled',
        'mode',
        'alwaysOnEnabled',
        'lockdownEnabled',
        'statusAvailable',
        'restartProfileStored',
      ])
        if (_protection.containsKey(key)) key: _protection[key],
    },
    'profileCount': _profiles.length,
    'subscriptionCount': _subscriptions.length,
    'settings': {
      'routingMode': _settings.routingMode.name,
      'appCount': _settings.apps.length,
      'dns': _settings.dns.name,
      'switchFastest': _switchFastest,
      'ipv6': _settings.ipv6,
      'mtu': _settings.mtu,
      'bypassLan': _settings.bypassLan,
      'bypassIran': _settings.bypassIran,
    },
    'logs': _logs
        .map(
          (entry) => {
            'time': entry.time.toUtc().toIso8601String(),
            'level': entry.level,
            'message': _redact(entry.message),
          },
        )
        .toList(),
  });

  String _redact(String value) => value
      .replaceAll(
        RegExp(r'authorization\s*:\s*[^\r\n]+', caseSensitive: false),
        'Authorization: [redacted]',
      )
      .replaceAll(
        RegExp(r'bearer\s+[^\s,;]+', caseSensitive: false),
        'Bearer [redacted]',
      )
      .replaceAll(
        RegExp(
          r'(password|passwd|token|secret|private[_-]?key|psk|cookie)\s*[:=]\s*[^\s,;]+',
          caseSensitive: false,
        ),
        '[credentials redacted]',
      )
      .replaceAll(RegExp(r'[a-zA-Z][a-zA-Z0-9+.-]*://\S+'), '[URL redacted]')
      .replaceAll(
        RegExp(r'\b[0-9a-fA-F]{8}-[0-9a-fA-F-]{27,}\b'),
        '[identifier redacted]',
      )
      .replaceAll(
        RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}\b'),
        '[IP address redacted]',
      )
      .replaceAll(RegExp(r'\b[A-Za-z0-9+/=_-]{32,}\b'), '[data redacted]');

  Future<void> addSubscription({
    required String name,
    required String url,
  }) async {
    _assertEditable(allowConnected: true);
    _validateSubscription(name, url);
    url = validateSubscriptionUrl(url.trim()).toString();
    if (_subscriptions.length >= 64) {
      throw const FormatException('You can save up to 64 subscriptions.');
    }
    if (_subscriptions.any(
      (v) => validateSubscriptionUrl(v.url).toString() == url.trim(),
    )) {
      throw const FormatException('This subscription is already saved.');
    }
    // Use a literal: JavaScript bit shifts truncate 1 << 32 to zero.
    final subscription = VpnSubscription(
      id: 's${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${Random.secure().nextInt(0x100000000).toRadixString(36)}',
      name: name.trim(),
      url: url.trim(),
    );
    await _replaceSubscription(subscription, adding: true);
  }

  void _validateSubscription(String name, String url) {
    if (preview) {
      throw const FormatException(
        'Subscription downloads are unavailable in the browser preview.',
      );
    }
    if (name.trim().isEmpty || name.length > 80) {
      throw const FormatException(
        'Subscription names must contain between 1 and 80 characters.',
      );
    }
    validateSubscriptionUrl(url.trim());
  }

  Future<void> editSubscription(
    String id, {
    required String name,
    required String url,
  }) async {
    _assertEditable();
    _validateSubscription(name, url);
    url = validateSubscriptionUrl(url.trim()).toString();
    final old = _subscriptions.where((v) => v.id == id).firstOrNull;
    if (old == null) throw const FormatException('Subscription not found.');
    if (_subscriptions.any(
      (v) =>
          v.id != id && validateSubscriptionUrl(v.url).toString() == url.trim(),
    )) {
      throw const FormatException('This URL is already saved.');
    }
    final next = old.copyWith(name: name.trim(), url: url.trim());
    if (old.url != next.url) {
      await _replaceSubscription(next);
      return;
    }
    final updated = _subscriptions.map((v) => v.id == id ? next : v).toList();
    await _saveVault(_profiles, updated);
    _subscriptions = updated;
    _notify();
  }

  Future<void> refreshSubscription(String id) async {
    _assertEditable(allowConnected: true);
    final subscription = _subscriptions.where((v) => v.id == id).firstOrNull;
    if (subscription == null) {
      throw const FormatException('Subscription not found.');
    }
    await _replaceSubscription(subscription);
  }

  Future<void> _replaceSubscription(
    VpnSubscription subscription, {
    bool adding = false,
  }) async {
    _subscriptionsBusy = true;
    final generationAtRefresh = _generation;
    _notify();
    var failureMessage = 'Could not download the subscription.';
    try {
      final response = await _subscriptionFetcher(subscription.url);
      failureMessage = 'Could not read the subscription server list.';
      final parsed = ProfileImporter.parseSubscription(response.body);
      final oldIds = subscription.profileIds.toSet();
      final oldSelection = selectedProfile;
      final oldProfiles = _profiles.where((p) => oldIds.contains(p.id));
      final replacements = _reuseSubscriptionIds(oldProfiles, parsed.profiles);
      final profiles = [
        ..._profiles.where((p) => !oldIds.contains(p.id)),
        ...replacements,
      ];
      if (profiles.length > 512) {
        throw const FormatException(
          'The total number of profiles would exceed 512.',
        );
      }
      final next = subscription.copyWith(
        lastUpdated: DateTime.now().toUtc(),
        profileIds: replacements.map((p) => p.id).toList(),
        clearError: true,
        usage: response.usage,
        clearUsage: response.usage == null,
      );
      final subscriptions = adding
          ? [..._subscriptions, next]
          : _subscriptions.map((s) => s.id == next.id ? next : s).toList();
      failureMessage = 'Could not save the subscription and its profiles.';
      if (oldIds.difference(next.profileIds.toSet()).isNotEmpty) {
        await _clearQuickSettingsProfile();
      }
      await _saveVault(profiles, subscriptions);
      _profiles = profiles;
      _subscriptions = subscriptions;
      if (selectedProfile == null) {
        final matching = replacements
            .where(
              (p) =>
                  p.name == oldSelection?.name &&
                  p.protocol == oldSelection?.protocol,
            )
            .firstOrNull;
        _selectedId = matching?.id ?? replacements.first.id;
        try {
          await _saveSetting('raah.selected.v1', _selectedId!);
        } catch (_) {
          _log(
            'Could not save the selected profile preference.',
            level: 'warning',
          );
        }
      }
      _log('Subscription updated. Received ${replacements.length} profile(s).');
      if (parsed.skipped > 0) {
        _log(
          'Skipped ${parsed.skipped} unsupported or invalid subscription entries.',
          level: 'warning',
        );
      }
      await _applyActiveSubscriptionUpdate(oldIds, generationAtRefresh);
      await _saveQuickSettingsProfile();
    } catch (error) {
      final message = error is FormatException
          ? error.message.toString()
          : failureMessage;
      if (!adding) {
        final subscriptions = _subscriptions
            .map(
              (s) =>
                  s.id == subscription.id ? s.copyWith(lastError: message) : s,
            )
            .toList();
        try {
          await _saveVault(_profiles, subscriptions);
          _subscriptions = subscriptions;
        } catch (_) {}
      }
      throw FormatException(message);
    } finally {
      _subscriptionsBusy = false;
      _notify();
    }
  }

  Future<void> _applyActiveSubscriptionUpdate(
    Set<String> oldIds,
    int generationAtRefresh,
  ) async {
    final previous = _runningProfile;
    final refreshed = selectedProfile;
    if (_disposed ||
        generationAtRefresh != _generation ||
        !_status.isConnected ||
        previous == null ||
        refreshed == null ||
        !oldIds.contains(previous.id)) {
      return;
    }
    if (jsonEncode(previous.config) == jsonEncode(refreshed.config)) {
      _runningProfile = refreshed;
      return;
    }
    final String config;
    try {
      config = _configuration(refreshed);
    } on FormatException catch (error) {
      _log(
        'Active profile could not be updated. ${error.message}',
        level: 'warning',
      );
      return;
    }
    await _replaceActiveTunnel(refreshed, config, ++_generation);
  }

  // Reserve exact matches first so a renamed duplicate cannot take an existing
  // server's identity. Consume each old ID at most once in the two passes.
  List<VpnProfile> _reuseSubscriptionIds(
    Iterable<VpnProfile> oldProfiles,
    List<VpnProfile> incoming,
  ) {
    final available = {
      for (final p in oldProfiles) p.id: (p, jsonEncode(p.config)),
    };
    final replacements = List<VpnProfile?>.filled(incoming.length, null);
    final configs = incoming.map((p) => jsonEncode(p.config)).toList();
    for (final sameName in [true, false]) {
      for (var i = 0; i < incoming.length; i++) {
        if (replacements[i] != null) continue;
        final p = incoming[i];
        final match = available.values
            .where(
              (entry) =>
                  entry.$2 == configs[i] &&
                  (!sameName || entry.$1.name == p.name),
            )
            .firstOrNull;
        if (match != null) {
          final old = match.$1;
          available.remove(old.id);
          replacements[i] = old.name == p.name
              ? old
              : old.copyWith(name: p.name);
        }
      }
    }
    return [
      for (var i = 0; i < incoming.length; i++) replacements[i] ?? incoming[i],
    ];
  }

  Future<void> refreshAllSubscriptions() async {
    _assertEditable();
    var failed = 0;
    for (final id in _subscriptions.map((v) => v.id).toList()) {
      try {
        await refreshSubscription(id);
      } catch (_) {
        failed++;
      }
    }
    if (failed > 0) {
      throw FormatException(
        'Could not update $failed subscription(s). Existing profiles were kept.',
      );
    }
  }

  Future<void> deleteSubscription(
    String id, {
    bool removeProfiles = true,
  }) async {
    _assertEditable();
    final subscription = _subscriptions.where((v) => v.id == id).firstOrNull;
    if (subscription == null) return;
    final removed = subscription.profileIds.toSet();
    final profiles = removeProfiles
        ? _profiles.where((p) => !removed.contains(p.id)).toList()
        : _profiles;
    final subscriptions = _subscriptions.where((v) => v.id != id).toList();
    if (profiles.length != _profiles.length) await _clearQuickSettingsProfile();
    await _saveVault(profiles, subscriptions);
    _profiles = profiles;
    _subscriptions = subscriptions;
    if (selectedProfile == null) {
      _selectedId = profiles.firstOrNull?.id;
      if (_selectedId == null) {
        await _removeSetting('raah.selected.v1');
      } else {
        await _saveSetting('raah.selected.v1', _selectedId!);
      }
    }
    _log('Subscription deleted.');
    await _saveQuickSettingsProfile();
    _notify();
  }

  Future<void> _saveQuickSettingsProfile() async {
    final profile = selectedProfile;
    if (_disposed || profile == null || _status.isBusy || _status.isConnected) {
      return;
    }
    if (_runtime case final QuickSettingsRuntime runtime) {
      try {
        await runtime.saveQuickSettingsProfile(
          config: _configuration(profile),
          appsMode: _settings.routingMode.name,
          packages: _settings.apps.map((app) => app.id).toList(),
        );
      } catch (_) {
        _log(
          'Could not prepare the selected profile for Quick Settings.',
          level: 'warning',
        );
      }
    }
  }

  Future<void> _clearQuickSettingsProfile() async {
    if (_runtime case final QuickSettingsRuntime runtime) {
      await runtime.clearQuickSettingsProfile();
    }
  }

  void _onRuntimeStatus(VpnStatus next) {
    if (_switchGeneration == _generation) return;
    final active = next.isConnected || next.isConnecting;
    if (active && next.externalStart) {
      // The native generation identifies a deliberate tap from Quick Settings.
      // An event queued before a disconnect must not start the app UI again.
      final id = next.externalStartId;
      if (id == null ||
          id <= _closedExternalStartId ||
          id < _externalStartId ||
          (_ready && _busy && !_wantConnection) ||
          _status.state == 'disconnecting') {
        return;
      }
      _externalStartId = id;
      _wantConnection = true;
    } else if (_ready && !_wantConnection && active) {
      return;
    }
    final failed =
        _status.isConnected &&
            _wantConnection &&
            !_busy &&
            (next.state == 'error' || next.state == 'disconnected') &&
            _autoFailoverAllowed
        ? _runningProfile
        : null;
    if (!_busy &&
        _externalStartId > _closedExternalStartId &&
        (next.state == 'disconnected' || next.state == 'error')) {
      _closedExternalStartId = _externalStartId;
      _wantConnection = false;
    }
    if (next.state == 'disconnecting' && !_busy) {
      stopSwitchFastest();
    }
    _onStatus(next);
    if (failed != null) unawaited(_switchToBackup(failed));
  }

  void _onStatus(VpnStatus next) {
    if (_status.state != next.state || _status.message != next.message) {
      _log(
        next.message ??
            switch (next.state) {
              'connected' => 'The device tunnel is active. Server connectivity still needs verification.',
              'connecting' => 'Connecting…',
              'disconnected' => 'Disconnected.',
              _ => 'Connection status changed.',
            },
        level: next.state == 'error' ? 'error' : 'info',
      );
    }
    final wasConnected = _status.isConnected;
    if (next.isConnected) _runningProfile ??= selectedProfile;
    if (next.state == 'disconnected' || next.isConnecting) {
      _runningProfile = null;
    }
    _status = next;
    if (!next.isConnected) {
      _cancelFailoverConfirmation();
      _exitCountryCode = null;
      _exitIpAddress = null;
      ++_latencyEpoch;
      _latencyTimer?.cancel();
      _connectionLatency = null;
    } else if (!wasConnected) {
      ++_latencyEpoch;
      _scheduleLatency();
    }
    _notify();
  }

  void _log(String message, {String level = 'info'}) {
    _logs.add(LogEntry(message, level: level));
    if (_logs.length > 200) _logs.removeAt(0);
  }

  void _notify() {
    _profileLatency.removeWhere(
      (id, entry) => !_profiles.any((p) => identical(p, entry.$1)),
    );
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _fastestSearch?.complete();
    _fastestSearch = null;
    _automaticSearch = false;
    _latencyTimer?.cancel();
    _cancelFailoverConfirmation();
    ++_latencyEpoch;
    ++_generation;
    _wantConnection = false;
    unawaited(_subscription?.cancel());
    unawaited(_runtime.dispose());
    super.dispose();
  }
}
