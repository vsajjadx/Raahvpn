import 'latency_web.dart' if (dart.library.io) 'latency_io.dart' as platform;

typedef LatencyProbe = Future<LatencyResult> Function(
  Map<String, dynamic> args,
);

class LatencyResult {
  const LatencyResult({required this.state, this.milliseconds, this.message});
  final String state;
  final int? milliseconds;
  final String? message;
  bool get successful => state == 'ok' && milliseconds != null;
  factory LatencyResult.fromMap(Map value) {
    final state = value['state'];
    final ms = value['milliseconds'];
    if (state == 'ok' && ms is int && ms >= 0 && ms <= 60000) {
      return LatencyResult(state: 'ok', milliseconds: ms);
    }
    return LatencyResult(
      state: state == 'unavailable' ? 'unavailable' : 'failed',
      message: value['message'] is String
          ? value['message'] as String
          : 'The HTTPS test did not succeed.',
    );
  }
}

Future<LatencyResult> probeLatency(Map<String, dynamic> args) async {
  try {
    final value = await platform.probeLatency(args);
    return value is Map
        ? LatencyResult.fromMap(value)
        : const LatencyResult(state: 'failed');
  } catch (_) {
    return const LatencyResult(
      state: 'failed',
      message: 'Could not complete the HTTPS delay test.',
    );
  }
}

/// Ask the active engine for the exit country through its selected outbound.
Future<String?> probeConnectionCountry() async {
  try {
    final value = await platform.probeLatency({
      'connected': true,
      'locate': true,
    });
    if (value is! Map || value['state'] != 'ok') return null;
    final country = value['countryCode'];
    return country is String && RegExp(r'^[A-Z]{2}$').hasMatch(country)
        ? country
        : null;
  } catch (_) {
    return null;
  }
}
