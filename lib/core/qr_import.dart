import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:zxing2/qrcode.dart';

import 'host_environment.dart';
import 'qr_share.dart';

const _camera = MethodChannel('dev.raah.vpn/qr_import');
const _maxImageBytes = 16 * 1024 * 1024;
const _maxDecodeSide = 2560;
const _imageTooLarge = FormatException('Choose a QR image up to 16 MB.');

Future<String?> scanQrCode() async {
  try {
    final text = await _camera.invokeMethod<String>('scan');
    if (text != null && text.trim().isEmpty) {
      throw const FormatException('The QR code contains no text.');
    }
    return text;
  } on PlatformException catch (e) {
    throw FormatException(e.message ?? 'Could not scan the QR code.');
  }
}

Future<String?> pickQrImage() async {
  if (isDesktopHost) {
    final image = await callDesktopHost('pickQrImage');
    if (image == null) return null;
    if (image is! String) {
      throw const FormatException('Could not read the selected QR image.');
    }
    if (image.length > ((_maxImageBytes + 2) ~/ 3) * 4) {
      throw _imageTooLarge;
    }
    return decodeQrImage(base64Decode(image));
  }
  final picked = await FilePicker.platform.pickFiles(
    dialogTitle: 'Choose QR image',
    type: FileType.image,
    withData: false,
    withReadStream: true,
    lockParentWindow: true,
  );
  if (picked == null) return null;
  final file = picked.files.single;
  if (file.size > _maxImageBytes) throw _imageTooLarge;
  final stream = file.readStream;
  if (stream == null) {
    throw const FormatException('Could not read the selected QR image.');
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (bytes.length + chunk.length > _maxImageBytes) throw _imageTooLarge;
    bytes.add(chunk);
  }
  return decodeQrImage(bytes.takeBytes());
}

Future<String> decodeQrImage(Uint8List bytes) async {
  if (bytes.length > _maxImageBytes) throw _imageTooLarge;
  ui.Image? image;
  ui.Codec? codec;
  late final ({Uint8List rgba, int width, int height}) pixels;
  try {
    codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (width, height) {
        if (width >= height && width > _maxDecodeSide) {
          return const ui.TargetImageSize(width: _maxDecodeSide);
        }
        if (height > _maxDecodeSide) {
          return const ui.TargetImageSize(height: _maxDecodeSide);
        }
        return ui.TargetImageSize(width: width, height: height);
      },
    );
    image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) throw const FormatException();
    pixels = (
      rgba: Uint8List.sublistView(data),
      width: image.width,
      height: image.height,
    );
  } catch (_) {
    throw const FormatException('Could not read the selected QR image.');
  } finally {
    image?.dispose();
    codec?.dispose();
  }

  final text = await compute(_readQrPixels, pixels);
  if (text == null) {
    throw const FormatException('No QR code was found in this image.');
  }
  if (text.trim().isEmpty) {
    throw const FormatException('The QR code contains no text.');
  }
  return text;
}

String? _readQrPixels(({Uint8List rgba, int width, int height}) image) {
  final rgba = image.rgba;
  final pixels = Int32List(image.width * image.height);
  for (var i = 0; i < pixels.length; i++) {
    final offset = i * 4;
    // Flutter returns premultiplied colors. Composite transparency onto white.
    final white = 255 - rgba[offset + 3];
    pixels[i] =
        ((rgba[offset] + white) << 16) |
        ((rgba[offset + 1] + white) << 8) |
        (rgba[offset + 2] + white);
  }
  final source = RGBLuminanceSource(image.width, image.height, pixels);
  final text = _readQrSource(source);
  if (text != null || image.width > 512 || image.height > 512) {
    return text;
  }

  // A second pass gives small, anti-aliased QR modules more pixels to sample.
  final width = image.width * 2;
  final height = image.height * 2;
  final scaled = Int8List(width * height);
  final luminance = source.getMatrix();
  for (var y = 0; y < height; y++) {
    final top = (y ~/ 2) * image.width;
    final bottom = y.isEven || y == height - 1 ? top : top + image.width;
    for (var x = 0; x < width; x++) {
      final left = x ~/ 2;
      final right = x.isEven || x == width - 1 ? left : left + 1;
      scaled[y * width + x] =
          ((luminance[top + left] & 255) +
              (luminance[top + right] & 255) +
              (luminance[bottom + left] & 255) +
              (luminance[bottom + right] & 255)) ~/
          4;
    }
  }
  return _readQrSource(
    RGBLuminanceSource.crop(scaled, width, height, 0, 0, width, height),
    tryGlobal: true,
  );
}

String? _readQrSource(LuminanceSource source, {bool tryGlobal = false}) {
  final reader = QRCodeReader();
  final hints = DecodeHints()..put(DecodeHintType.tryHarder);
  for (final input in [source, source.invert()]) {
    final binarizers = [
      HybridBinarizer(input),
      if (tryGlobal) GlobalHistogramBinarizer(input),
    ];
    for (final binarizer in binarizers) {
      try {
        return decodedQrText(
          reader.decode(BinaryBitmap(binarizer), hints: hints),
        );
      } on ReaderException {
        // Try the remaining thresholding and polarity combinations.
      }
    }
  }
  return null;
}
