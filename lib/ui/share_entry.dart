import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data' show Int8List;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/host_environment.dart';
import '../core/qr_share.dart';
import '../core/shared_entry.dart';
import 'widgets.dart';

Future<void> showShareEntry(BuildContext context, SharedEntry entry) =>
    showDialog<void>(
      context: context,
      builder: (_) => _ShareEntryDialog(entry: entry),
    );

class _ShareEntryDialog extends StatefulWidget {
  const _ShareEntryDialog({required this.entry});

  final SharedEntry entry;

  @override
  State<_ShareEntryDialog> createState() => _ShareEntryDialogState();
}

class _ShareEntryDialogState extends State<_ShareEntryDialog> {
  late final _contents = widget.entry.fileContents;
  late final _bytes = Uint8List.fromList(utf8.encode(_contents));
  late final _shareText = widget.entry.shareText;
  List<Int8List>? _qr;
  String? _message;
  bool _error = false;
  bool _saving = false;
  bool get _canExport => _bytes.length <= SharedEntry.maxFileBytes;

  void _setMessage(String? message, {bool error = false}) {
    setState(() {
      _message = message;
      _error = error;
    });
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: _shareText));
      if (mounted) {
        _setMessage(
          widget.entry.directLink == null
              ? 'Configuration copied.'
              : 'Link copied.',
        );
      }
    } catch (_) {
      if (mounted) _setMessage('Could not copy the entry.', error: true);
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      final saved = isDesktopHost
          ? await callDesktopHost('saveSharedEntry', {
                  'fileName': widget.entry.fileName,
                  'contents': _contents,
                }) ==
                true
          : await FilePicker.platform.saveFile(
                  dialogTitle: 'Save Raah share file',
                  fileName: widget.entry.fileName,
                  type: FileType.custom,
                  allowedExtensions: ['json'],
                  bytes: _bytes,
                  lockParentWindow: true,
                ) !=
                null;
      if (mounted && (saved || (kIsWeb && !isDesktopHost))) {
        _setMessage(saved ? 'File saved.' : 'Download started.');
      }
    } catch (_) {
      if (mounted) _setMessage('Could not save the file.', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openQr() async {
    final List<Int8List>? qr;
    try {
      qr = _qr ??= encodeShareQr(_shareText);
    } catch (_) {
      _setMessage('Could not generate the QR code.', error: true);
      return;
    }
    final matrix = qr;
    if (matrix == null) {
      _setMessage(
        'This entry is too large for a QR code. Save or copy the entry.',
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) {
        final view = MediaQuery.sizeOf(context);
        final side = min(view.width - 64, view.height - 136).clamp(1.0, 320.0);
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 12,
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'QR code',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SizedBox.square(
                      dimension: side,
                      child: Semantics(
                        image: true,
                        label: 'Raah share QR code',
                        child: CustomPaint(painter: _QrPainter(matrix)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Close'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isSubscription = widget.entry.subscriptionUrl != null;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      scrollable: true,
      title: Text(isSubscription ? 'Share subscription' : 'Share profile'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.entry.name,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 14),
            Notice(
              text: isSubscription
                  ? 'The file, link, and QR code include the full provider URL and any access tokens in it. Share them only with people you trust.'
                  : 'The file, link, and QR code include connection details and any saved passwords or private keys. Share them only with people you trust.',
              icon: Icons.key_outlined,
            ),
            const SizedBox(height: 14),
            if (widget.entry.directLink case final link?)
              SelectableText(
                link,
                style: const TextStyle(color: muted, fontSize: 12),
              ),
            if (!_canExport) ...[
              const SizedBox(height: 14),
              const Notice(
                text: 'This entry exceeds the 1 MB share limit.',
                error: true,
              ),
            ],
            if (_message case final message?) ...[
              const SizedBox(height: 14),
              Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  style: TextStyle(
                    color: _error ? const Color(0xffe68e85) : green,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        TextButton(
          onPressed: _canExport && !_saving ? _openQr : null,
          child: const Text('Show QR code'),
        ),
        OutlinedButton.icon(
          onPressed: _canExport && !_saving ? _copy : null,
          icon: const Icon(Icons.link_rounded, size: 17),
          label: Text(
            widget.entry.directLink == null
                ? 'Copy configuration'
                : 'Copy link',
          ),
        ),
        FilledButton.icon(
          onPressed: _canExport && !_saving ? _save : null,
          icon: const Icon(Icons.download_rounded, size: 17),
          label: const Text('Save file'),
        ),
      ],
    );
  }
}

class _QrPainter extends CustomPainter {
  const _QrPainter(this.matrix);

  final List<Int8List> matrix;

  @override
  void paint(Canvas canvas, Size size) {
    // Four white modules form the quiet zone required by QR readers.
    const margin = 4;
    final side = size.shortestSide;
    final modules = matrix.length + margin * 2;
    final scale = side / modules;
    final dark = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    for (var y = 0; y < matrix.length; y++) {
      for (var x = 0; x < matrix[y].length; x++) {
        if (matrix[y][x] == 1) {
          canvas.drawRect(
            Rect.fromLTWH(
              (x + margin) * scale,
              (y + margin) * scale,
              scale,
              scale,
            ),
            dark,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.matrix != matrix;
}
