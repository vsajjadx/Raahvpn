import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'host_environment.dart';
import 'library_limits.dart';
import 'profile_backup.dart';
import 'profile_file_drop_native.dart'
    if (dart.library.js_interop) 'profile_file_drop_web.dart'
    as platform;

typedef ProfileFile = ({String name, Uint8List bytes});
typedef ProfileFileReader = Future<ProfileFile> Function();
typedef DropHandler = Future<void> Function(List<ProfileFileReader> files);
typedef DropError = void Function(String message);

VoidCallback listenForProfileFiles({
  required bool Function() accepting,
  required DropHandler onFile,
  required DropError onError,
}) => platform.listenForProfileFiles(accepting, onFile, onError);

typedef VoidCallback = void Function();

Future<ProfileFile?> chooseProfileFile({bool backupOnly = false}) async {
  final files = await chooseProfileFiles(
    backupOnly: backupOnly,
    multiple: false,
  );
  return files == null ? null : files.single();
}

Future<List<ProfileFileReader>?> chooseProfileFiles({
  bool backupOnly = false,
  bool multiple = true,
}) async {
  if (isDesktopHost && !multiple) {
    final result = await callDesktopHost('pickProfileFile', {
      if (backupOnly) 'backupOnly': true,
    });
    if (result == null) return null;
    final value = result as Map;
    return [
      () async => (
        name: value['name'] as String,
        bytes: base64Decode(value['base64'] as String),
      ),
    ];
  }
  final result = await FilePicker.platform.pickFiles(
    type: backupOnly ? FileType.custom : FileType.any,
    allowedExtensions: backupOnly ? ['zip'] : null,
    allowMultiple: multiple,
    withData: false,
    withReadStream: true,
  );
  if (result == null || result.files.isEmpty) return null;
  if (result.files.length > maxImportFiles) {
    throw const FormatException(
      'Import up to $maxImportFiles files at a time.',
    );
  }
  return [for (final file in result.files) () => _readPickedFile(file)];
}

Future<ProfileFile> _readPickedFile(PlatformFile file) async {
  if (file.size > maxBackupBytes) {
    throw const FormatException('The file exceeds 8 MB.');
  }
  final bytes = BytesBuilder(copy: false);
  if (file.bytes case final data?) {
    bytes.add(data);
  } else if (file.readStream case final stream?) {
    await for (final chunk in stream) {
      if (bytes.length + chunk.length > maxBackupBytes) {
        throw const FormatException('The file exceeds 8 MB.');
      }
      bytes.add(chunk);
    }
  } else {
    throw const FormatException('Could not read the selected file.');
  }
  return (name: file.name, bytes: bytes.takeBytes());
}

String profileFileText(ProfileFile file) {
  if (file.bytes.length > maxConfigFileBytes) {
    throw const FormatException('Configuration files must be 2 MB or smaller.');
  }
  try {
    return utf8.decode(file.bytes);
  } on FormatException {
    throw const FormatException('Choose a supported UTF-8 configuration file.');
  }
}

Future<bool> saveProfileBackup(Uint8List bytes) async {
  if (isDesktopHost) {
    return await callDesktopHost('saveProfileBackup', {
          'base64': base64Encode(bytes),
        }) ==
        true;
  }
  final path = await FilePicker.platform.saveFile(
    dialogTitle: 'Export Raah backup',
    fileName: backupFileName,
    allowedExtensions: ['zip'],
    type: FileType.custom,
    bytes: bytes,
    lockParentWindow: true,
  );
  return path != null || kIsWeb;
}
