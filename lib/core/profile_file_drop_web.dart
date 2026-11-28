import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'library_limits.dart';
import 'profile_backup.dart';
import 'profile_files.dart';

VoidCallback listenForProfileFiles(
  bool Function() accepting,
  DropHandler onFile,
  DropError onError,
) {
  final over = ((web.DragEvent event) {
    final transfer = event.dataTransfer;
    if (transfer == null ||
        !transfer.types.toDart.any((type) => type.toDart == 'Files')) {
      return;
    }
    event.preventDefault();
    transfer.dropEffect = accepting() ? 'copy' : 'none';
  }).toJS;
  Future<ProfileFile> read(web.File file) async {
    if (file.size > maxBackupBytes) {
      throw const FormatException('The file exceeds 8 MB.');
    }
    final buffer = (await file.arrayBuffer().toDart).toDart;
    return (name: file.name, bytes: Uint8List.view(buffer));
  }

  final drop = ((web.DragEvent event) {
    final files = event.dataTransfer?.files;
    if (files == null || files.length == 0) return;
    event.preventDefault();
    if (!accepting()) return;
    final count = files.length;
    if (count > maxImportFiles) {
      onError('Import up to $maxImportFiles files at a time.');
      return;
    }
    // Browsers only expose DataTransfer files during the drop callback.
    final selected = [
      for (var index = 0; index < count; index++) files.item(index)!,
    ];
    unawaited(onFile([for (final file in selected) () => read(file)]));
  }).toJS;
  web.window.addEventListener('dragover', over, true.toJS);
  web.window.addEventListener('drop', drop, true.toJS);
  return () {
    web.window.removeEventListener('dragover', over, true.toJS);
    web.window.removeEventListener('drop', drop, true.toJS);
  };
}
