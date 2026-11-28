import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';

const _assets = 'assets/ip_map/';
const _columns = 90;
const _rows = 45;
const _tileSize = 4;

class IpMapPoint {
  const IpMapPoint(this.latitude, this.longitude);

  final double latitude, longitude;

  static double projectLatitude(double latitude) {
    final angle = latitude.clamp(-85.0, 85.0) * math.pi / 180;
    return math.log(math.tan(math.pi / 4 + angle / 2)) * 180 / math.pi;
  }

  static double inverseLatitude(double y) =>
      (2 * math.atan(math.exp(y * math.pi / 180)) - math.pi / 2) *
      180 /
      math.pi;
}

class IpMapTile {
  const IpMapTile(this.west, this.south, this.layers);

  final double west, south;
  // Land, lakes, boundaries, rivers, roads, and towns.
  final List<dynamic> layers;
}

class IpMapScene {
  const IpMapScene(this.center, this.tiles, this.countryCode, this.overview);

  final String countryCode;
  final List<List<int>> overview;

  /// The horizontal span in Mercator degrees at the card's default zoom.
  static const span = 2.35;

  final IpMapPoint center;
  final List<IpMapTile> tiles;
}

class IpMapData {
  IpMapData({AssetBundle? bundle}) : _bundle = bundle ?? rootBundle;

  static final shared = IpMapData();

  final AssetBundle _bundle;
  Future<Map<String, dynamic>>? _index;
  Future<ByteData>? _terrain;
  Future<List<List<int>>>? _overview;

  Future<IpMapScene?> locate(String address) async {
    try {
      final location = await _location(address);
      if (location == null) return null;
      return IpMapScene(
        location.point,
        await _tiles(location.point),
        location.countryCode,
        await (_overview ??= _loadOverview()),
      );
    } catch (_) {
      return null;
    }
  }

  Future<List<List<int>>> _loadOverview() async {
    final data = await _bundle.load('${_assets}overview.z');
    final bytes = ZLibDecoder().decodeBytes(Uint8List.sublistView(data));
    return (jsonDecode(utf8.decode(bytes)) as List)
        .map((polygon) => (polygon as List).cast<int>())
        .toList(growable: false);
  }

  Future<({IpMapPoint point, String countryCode})?> _location(
    String address,
  ) async {
    if (address.isEmpty || address.length > 45 || address.contains('%')) {
      return null;
    }
    var ip = address.contains(':')
        ? Uri.parseIPv6Address(address)
        : Uri.parseIPv4Address(address);
    if (ip.length == 16 &&
        ip.take(10).every((byte) => byte == 0) &&
        ip[10] == 255 &&
        ip[11] == 255) {
      ip = ip.sublist(12);
    }
    final family = ip.length == 4 ? 'v4' : 'v6';
    final addressKey = ip
        .map((v) => v.toRadixString(16).padLeft(2, '0'))
        .join();
    final index = await (_index ??= _bundle
        .loadString('${_assets}ip-index.json')
        .then((text) => jsonDecode(text) as Map<String, dynamic>));
    final starts = index[family] as List;
    final blockIndex = _lastAtOrBefore(
      starts.length,
      (i) => (starts[i][0] as String).compareTo(addressKey) <= 0,
    );
    if (blockIndex < 0) return null;
    final prefix = starts[blockIndex][1] as int;
    final suffix = ip.length - prefix;
    final stride = suffix + 6;
    final file = '$family-${blockIndex.toString().padLeft(3, '0')}.z';
    final block = await _bundle.load('$_assets$file');
    final entries = ZLibDecoder().decodeBytes(Uint8List.sublistView(block));
    if (entries.isEmpty || entries.length % stride != 0) return null;
    final count = entries.length ~/ stride;
    final prefixKey = addressKey.substring(0, prefix * 2);
    final indexKey = starts[blockIndex][0] as String;
    // A gap before the next block still belongs to this block's final range.
    final row = indexKey.startsWith(prefixKey)
        ? _lastAtOrBefore(count, (i) {
            final offset = i * stride;
            for (var j = 0; j < suffix; j++) {
              final diff = entries[offset + j] - ip[prefix + j];
              if (diff != 0) return diff < 0;
            }
            return true;
          })
        : count - 1;
    if (row < 0) return null;
    final raw = ByteData.sublistView(Uint8List.fromList(entries));
    final offset = row * stride + suffix;
    final latitude = raw.getInt16(offset) / 100;
    final longitude = raw.getInt16(offset + 2) / 100;
    if (latitude.abs() > 85 || longitude.abs() > 180) return null;
    final country = String.fromCharCodes(
      entries.getRange(offset + 4, offset + 6),
    );
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(country) || country == 'ZZ') {
      return null;
    }
    return (point: IpMapPoint(latitude, longitude), countryCode: country);
  }

  Future<List<IpMapTile>> _tiles(IpMapPoint center) async {
    final data = await (_terrain ??= _bundle.load('${_assets}terrain.bin'));
    const headerSize = (_columns * _rows + 1) * 4;
    final y = IpMapPoint.projectLatitude(center.latitude);
    const radius = IpMapScene.span / 2;
    final west = ((center.longitude - radius + 180) / _tileSize).floor();
    final east = ((center.longitude + radius + 180) / _tileSize).floor();
    final south = ((IpMapPoint.inverseLatitude(y - radius) + 90) / _tileSize)
        .floor();
    final north = ((IpMapPoint.inverseLatitude(y + radius) + 90) / _tileSize)
        .floor();
    final tiles = <IpMapTile>[];
    for (var row = south; row <= north; row++) {
      if (row < 0 || row >= _rows) continue;
      for (var column = west; column <= east; column++) {
        final index = row * _columns + column % _columns;
        final start = data.getUint32(index * 4) + headerSize;
        final end = data.getUint32((index + 1) * 4) + headerSize;
        if (start == end) continue;
        final bytes = ZLibDecoder().decodeBytes(
          Uint8List.sublistView(data, start, end),
        );
        tiles.add(
          IpMapTile(
            (column * _tileSize - 180).toDouble(),
            (row * _tileSize - 90).toDouble(),
            jsonDecode(utf8.decode(bytes)) as List<dynamic>,
          ),
        );
      }
    }
    return tiles;
  }
}

int _lastAtOrBefore(int count, bool Function(int) accepts) {
  var left = 0;
  var right = count;
  while (left < right) {
    final middle = (left + right) ~/ 2;
    if (accepts(middle)) {
      left = middle + 1;
    } else {
      right = middle;
    }
  }
  return left - 1;
}
