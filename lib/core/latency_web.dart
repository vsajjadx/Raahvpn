import 'host_environment.dart';

Future<dynamic> probeLatency(Map<String, dynamic> args) async {
  if (!isDesktopHost) {
    return {
      'state': 'unavailable',
      'message': 'Real delay is available in the installed apps.',
    };
  }
  return callDesktopHost('probeLatency', args);
}
