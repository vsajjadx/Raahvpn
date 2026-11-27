import 'dart:io';

import 'package:flutter/services.dart';

Future<dynamic> probeLatency(Map<String, dynamic> args) async {
  if (!Platform.isAndroid) {
    return {
      'state': 'unavailable',
      'message':
          'Use the packaged Android or Windows app for real delay tests.',
    };
  }
  return const MethodChannel('dev.raah.vpn/control')
      .invokeMethod<dynamic>('probeLatency', args);
}
