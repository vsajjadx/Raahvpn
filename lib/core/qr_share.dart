import 'dart:convert';
import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// Maximum byte-mode capacity of a version 40 QR code at level M.
const maxShareQrCharacters = 2331;

List<Int8List>? encodeShareQr(String link) {
  final isAscii = link.codeUnits.every((unit) => unit < 128);
  if (link.length > maxShareQrCharacters) return null;
  if (isAscii) {
    return Encoder.encode(link, ErrorCorrectionLevel.m).matrix?.bytes;
  }
  // A UTF-8 ECI marker consumes part of the byte-mode capacity.
  if (utf8.encode(link).length >= maxShareQrCharacters) return null;
  final hints = EncodeHints()
    ..put(EncodeHintType.characterSet, CharacterSetECI.UTF8);
  return Encoder.encode(
    link,
    ErrorCorrectionLevel.m,
    hints: hints,
  ).matrix?.bytes;
}

/// Recover UTF-8 byte mode when the Dart decoder treated octets as signed.
String decodedQrText(Result result) {
  final segments = result.resultMetadata[ResultMetadataType.byteSegments];
  if (result.text.contains('\uFFFD') &&
      segments is List &&
      segments.length == 1 &&
      segments.single is Int8List) {
    try {
      final bytes = segments.single as Int8List;
      return utf8.decode(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } on FormatException {
      // The QR may use another encoding. Retain the decoder's normal result.
    }
  }
  return result.text;
}
