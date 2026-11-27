import 'dart:convert';

import 'latency_web.dart' if (dart.library.io) 'latency_io.dart' as platform;
import 'subscription_fetcher.dart';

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

typedef ConnectionIdentity = ({String? countryCode, String? ipAddress});

/// Ask the active engine to measure the exit through its selected outbound.
Future<ConnectionIdentity?> probeConnectionIdentity() async {
  try {
    final value = await platform.probeLatency({
      'connected': true,
      'locate': true,
    });
    if (value is! Map || value['state'] != 'ok') return null;
    final country = value['countryCode'];
    return (
      countryCode: country is String && RegExp(r'^[A-Z]{2}$').hasMatch(country)
          ? country
          : null,
      ipAddress: _ipAddress(value['ipAddress']),
    );
  } catch (_) {
    return null;
  }
}

/// Fetch only the current public IP from the same service the VPN engine uses.
Future<String?> probePublicIp() async {
  try {
    final response = await fetchSubscription(
      'https://www.cloudflare.com/cdn-cgi/trace',
    ).timeout(const Duration(seconds: 7));
    if (response.body.length > 4096) return null;
    final fields = const LineSplitter()
        .convert(response.body)
        .where((line) => line.startsWith('ip='));
    return fields.length == 1
        ? _ipAddress(fields.single.substring(3).trim())
        : null;
  } catch (_) {
    return null;
  }
}

String? _ipAddress(Object? value) {
  if (value is! String || !RegExp(r'^[0-9a-fA-F:.]{2,45}$').hasMatch(value)) {
    return null;
  }
  if (value.contains(':')) {
    try {
      Uri.parseIPv6Address(value);
      return value;
    } on FormatException {
      return null;
    }
  }
  final parts = value.split('.');
  return parts.length == 4 &&
          parts.every(
            (part) =>
                RegExp(r'^\d{1,3}$').hasMatch(part) && int.parse(part) <= 255,
          )
      ? value
      : null;
}
