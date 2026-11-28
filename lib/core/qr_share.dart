import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// Maximum byte-mode capacity of a version 40 QR code at level M.
const maxShareQrCharacters = 2331;

List<Int8List>? encodeShareQr(String link) {
  // Shared links are ASCII, so character and byte lengths are equal.
  if (link.length > maxShareQrCharacters) return null;
  return Encoder.encode(link, ErrorCorrectionLevel.m).matrix?.bytes;
}
