import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';

import 'library_limits.dart';
import 'profile_files.dart';

VoidCallback listenForProfileFiles(
  bool Function() accepting,
  DropHandler onFile,
  DropError onError,
) {
  if (defaultTargetPlatform != TargetPlatform.android) return () {};
  const files = MethodChannel('dev.raah.vpn/profile_files');
  final subscription = const EventChannel('dev.raah.vpn/profile_file_drop')
      .receiveBroadcastStream()
      .listen(
        (event) async {
          if (event is! Map) return;
          if (event['error'] case final String message) {
            if (accepting()) onError(message);
            return;
          }
          final id = event['id'];
          final count = event['count'];
          if (id is! int ||
              count is! int ||
              count < 1 ||
              count > maxImportFiles) {
            return;
          }
          try {
            if (!accepting()) return;
            await onFile([
              for (var index = 0; index < count; index++)
                () async {
                  final result = await files.invokeMapMethod<String, dynamic>(
                    'read',
                    {'id': id, 'index': index},
                  );
                  if (result?['name'] is! String ||
                      result?['bytes'] is! Uint8List) {
                    throw const FormatException(
                      'Could not read the dropped file.',
                    );
                  }
                  return (
                    name: result!['name'] as String,
                    bytes: result['bytes'] as Uint8List,
                  );
                },
            ]);
          } finally {
            try {
              await files.invokeMethod<void>('release', {'id': id});
            } on PlatformException {
              // The native Activity releases permissions when it closes.
            } on MissingPluginException {
              // The native Activity releases permissions when it closes.
            }
          }
        },
        onError: (Object error) {
          if (error is! MissingPluginException && accepting()) {
            onError('Could not receive a dropped file.');
          }
        },
      );
  return () => unawaited(subscription.cancel());
}
