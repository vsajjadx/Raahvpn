import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/host_environment.dart';
import '../core/ip_map_data.dart';

class IpLocationMap extends StatefulWidget {
  const IpLocationMap({super.key, required this.address});

  final String address;

  @override
  State<IpLocationMap> createState() => _IpLocationMapState();
}

class _IpLocationMapState extends State<IpLocationMap> {
  late Future<IpMapScene?> _scene;

  @override
  void initState() {
    super.initState();
    _scene = IpMapData.shared.locate(widget.address);
  }

  @override
  void didUpdateWidget(covariant IpLocationMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.address != widget.address) {
      _scene = IpMapData.shared.locate(widget.address);
    }
  }

  Future<void> _openAttribution() async {
    try {
      if (isDesktopHost) {
        await callDesktopHost('openIpMapAttribution');
      } else {
        await const MethodChannel('dev.raah.vpn/control')
            .invokeMethod<void>('openIpMapAttribution');
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('IP location data by https://db-ip.com'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<IpMapScene?>(
    future: _scene,
    builder: (context, snapshot) {
      final scene = snapshot.data;
      if (snapshot.connectionState != ConnectionState.done || scene == null) {
        return const SizedBox.shrink();
      }
      final canOpen =
          isDesktopHost ||
          (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Semantics(
          label: 'Approximate IP location',
          image: true,
          child: Container(
            key: const ValueKey('ip-location-map'),
            height: 104,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xff334659)),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  child: CustomPaint(painter: _MapPainter(scene)),
                ),
                Positioned(
                  bottom: 3,
                  right: 5,
                  child: Tooltip(
                    message:
                        'IP location by DB-IP. Map data from Natural Earth.',
                    child: Material(
                      borderRadius: BorderRadius.circular(4),
                      color: const Color(0xe7131d29),
                      child: InkWell(
                        onTap: canOpen ? _openAttribution : null,
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 3,
                          ),
                          child: Text(
                            'DB-IP · Natural Earth',
                            style: TextStyle(
                              color: Color(0xffc1cbd4),
                              fontSize: 8,
                              height: 1.15,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _MapPainter extends CustomPainter {
  const _MapPainter(this.scene);

  final IpMapScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()..isAntiAlias = true;
    final center = Offset(size.width / 2, size.height / 2);
    final latitude = IpMapPoint.projectLatitude(scene.center.latitude);
    final scale = size.width / IpMapScene.span;
    canvas.drawRect(Offset.zero & size, paint..color = const Color(0xff112437));
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    Offset project(IpMapTile tile, List coords, int i) {
      final lon = tile.west + (coords[i] as int) / 1000;
      final lat = tile.south + (coords[i + 1] as int) / 1000;
      return Offset(
        center.dx + (lon - scene.center.longitude) * scale,
        center.dy - (IpMapPoint.projectLatitude(lat) - latitude) * scale,
      );
    }

    void trace(Path path, IpMapTile tile, List coords, {required bool ring}) {
      if (coords.length < 4) return;
      final start = project(tile, coords, 0);
      path.moveTo(start.dx, start.dy);
      for (var i = 2; i < coords.length; i += 2) {
        final next = project(tile, coords, i);
        path.lineTo(next.dx, next.dy);
      }
      if (ring) path.close();
    }

    const colors = [
      Color(0xff243741),
      Color(0xff112437),
      Color(0xff4c626b),
      Color(0xff345877),
      Color(0xff65705d),
    ];
    for (var layer = 0; layer < colors.length; layer++) {
      final polygon = layer < 2;
      paint
        ..color = colors[layer]
        ..style = polygon ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = layer == 4 ? 0.9 : 0.7
        ..strokeCap = StrokeCap.round;
      for (final tile in scene.tiles) {
        for (final shape in tile.layers[layer] as List) {
          final path = Path()..fillType = PathFillType.evenOdd;
          if (polygon) {
            for (final ring in shape as List) {
              trace(path, tile, ring as List, ring: true);
            }
          } else {
            trace(path, tile, shape as List, ring: false);
          }
          canvas.drawPath(path, paint);
        }
      }
    }

    final labels = <({Offset point, String name, int rank})>[];
    for (final tile in scene.tiles) {
      for (final place in tile.layers[5] as List) {
        final item = place as List;
        final point = project(tile, item, 0);
        if (Rect.fromLTWH(
          8,
          12,
          size.width - 16,
          size.height - 36,
        ).contains(point)) {
          labels.add((
            point: point,
            name: item[2] as String,
            rank: item[3] as int,
          ));
        }
      }
    }
    labels.sort((a, b) => a.rank.compareTo(b.rank));
    final reserved = <Rect>[
      Rect.fromCenter(center: center.translate(0, -8), width: 29, height: 34),
    ];
    var shown = 0;
    paint.style = PaintingStyle.fill;
    for (final item in labels) {
      if (shown >= 4) break;
      final text = TextPainter(
        text: TextSpan(
          text: item.name,
          style: const TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w600,
            color: Color(0xffd2dde2),
            shadows: [Shadow(color: Color(0xff101822), blurRadius: 3)],
          ),
        ),
        maxLines: 1,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width / 3);
      final origin = item.point.translate(4, -text.height * .5);
      final bounds = (origin & text.size).inflate(4);
      if (bounds.right > size.width || reserved.any(bounds.overlaps)) {
        text.dispose();
        continue;
      }
      reserved.add(bounds);
      canvas.drawCircle(
        item.point,
        1.3,
        paint..color = const Color(0xffabbabe),
      );
      text.paint(canvas, origin);
      text.dispose();
      shown++;
    }

    canvas.drawCircle(center, 12, paint..color = const Color(0x268ff6d2));
    canvas.drawCircle(center, 3, paint..color = const Color(0xff8ff6d2));
    final pin = Path()
      ..moveTo(center.dx, center.dy)
      ..cubicTo(
        center.dx - 3,
        center.dy - 4,
        center.dx - 9,
        center.dy - 11,
        center.dx - 9,
        center.dy - 16,
      )
      ..cubicTo(
        center.dx - 9,
        center.dy - 28,
        center.dx + 9,
        center.dy - 28,
        center.dx + 9,
        center.dy - 16,
      )
      ..cubicTo(
        center.dx + 9,
        center.dy - 11,
        center.dx + 3,
        center.dy - 4,
        center.dx,
        center.dy,
      )
      ..close();
    canvas.drawShadow(pin, const Color(0xff0c161b), 3, false);
    canvas.drawPath(pin, paint..color = const Color(0xff8ff6d2));
    canvas.drawCircle(
      center.translate(0, -17),
      3.2,
      paint..color = const Color(0xff153331),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MapPainter oldDelegate) =>
      !identical(oldDelegate.scene, scene);
}
