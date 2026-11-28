import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/host_environment.dart';
import '../core/ip_map_data.dart';

class IpLocationMap extends StatefulWidget {
  const IpLocationMap({super.key, required this.scene});

  final IpMapScene? scene;

  @override
  State<IpLocationMap> createState() => _IpLocationMapState();
}

class _IpLocationMapState extends State<IpLocationMap>
    with SingleTickerProviderStateMixin {
  late final AnimationController _flight;
  IpMapScene? _target;
  IpMapScene? _departure;
  _MapCamera? _origin;

  @override
  void initState() {
    super.initState();
    _target = widget.scene;
    _flight = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1150),
      value: 1,
    );
  }

  @override
  void didUpdateWidget(covariant IpLocationMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.scene;
    final previous = _target;
    if (next == null || identical(next, previous)) return;
    final samePoint =
        previous?.center.latitude == next.center.latitude &&
        previous?.center.longitude == next.center.longitude;
    if (previous == null ||
        samePoint ||
        MediaQuery.disableAnimationsOf(context)) {
      _target = next;
      _departure = null;
      _origin = null;
      _flight.value = 1;
      return;
    }
    _origin = _camera;
    _departure = previous;
    _target = next;
    _flight.forward(from: 0);
  }

  _MapCamera get _camera {
    final target = _MapCamera.forPoint(_target!.center);
    final origin = _origin;
    final time = _flight.value;
    if (origin == null || time == 1) return target;
    final dx = _longitudeNear(target.x, origin.x) - origin.x;
    final dy = target.y - origin.y;
    final progress = Curves.easeInOutCubic.transform(time);
    final cruiseSpan = (math.sqrt(dx * dx + dy * dy) * 1.5).clamp(
      IpMapScene.span,
      230.0,
    );
    final base = lerpDouble(
      math.log(origin.span),
      math.log(target.span),
      progress,
    )!;
    final height = math.max(0.0, math.log(cruiseSpan) - base);
    final zoom = math.exp(base + height * math.sin(math.pi * time));
    return _MapCamera(origin.x + dx * progress, origin.y + dy * progress, zoom);
  }

  @override
  void dispose() {
    _flight.dispose();
    super.dispose();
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
  Widget build(BuildContext context) {
    final target = _target;
    if (target == null) return const SizedBox.shrink();
    final stale = widget.scene == null;
    final canOpen =
        isDesktopHost ||
        (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: stale ? 'Previous IP location' : 'Approximate IP location',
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
                child: AnimatedBuilder(
                  animation: _flight,
                  builder: (context, _) => CustomPaint(
                    painter: _MapPainter(
                      scene: target,
                      camera: _camera,
                      departure: _flight.isAnimating ? _departure : null,
                      stale: stale,
                    ),
                  ),
                ),
              ),
              if (stale)
                const Positioned(
                  left: 5,
                  top: 4,
                  child: ExcludeSemantics(
                    child: _MapCaption(text: 'Previous IP location'),
                  ),
                ),
              Positioned(
                bottom: 3,
                right: 5,
                child: Tooltip(
                  message: 'IP location by DB-IP. Map data from Natural Earth.',
                  child: _MapCaption(
                    text: 'DB-IP · Natural Earth',
                    onTap: canOpen ? _openAttribution : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MapCaption extends StatelessWidget {
  const _MapCaption({required this.text, this.onTap});

  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    borderRadius: BorderRadius.circular(4),
    color: const Color(0xe7131d29),
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        child: Text(
          text,
          style: const TextStyle(
            color: Color(0xffc1cbd4),
            fontSize: 8,
            height: 1.15,
          ),
        ),
      ),
    ),
  );
}

class _MapCamera {
  const _MapCamera(this.x, this.y, this.span);

  factory _MapCamera.forPoint(IpMapPoint point) => _MapCamera(
    point.longitude,
    IpMapPoint.projectLatitude(point.latitude),
    IpMapScene.span,
  );

  final double x, y, span;
}

double _longitudeNear(double longitude, double anchor) =>
    anchor + (longitude - anchor + 180) % 360 - 180;

class _MapPainter extends CustomPainter {
  const _MapPainter({
    required this.scene,
    required this.camera,
    required this.departure,
    required this.stale,
  });

  final IpMapScene scene;
  final _MapCamera camera;
  final IpMapScene? departure;
  final bool stale;

  static const _water = Color(0xff112437);
  static const _land = Color(0xff243741);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()..isAntiAlias = true;
    final center = Offset(size.width / 2, size.height / 2);
    final scale = size.width / camera.span;
    final area = Offset.zero & size;
    canvas.drawRect(area, paint..color = _water);
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    Offset projectPosition(double longitude, double latitude) => Offset(
      center.dx + (longitude - camera.x) * scale,
      center.dy - (IpMapPoint.projectLatitude(latitude) - camera.y) * scale,
    );

    Offset project(IpMapTile tile, List coords, int i) => projectPosition(
      _longitudeNear(tile.west, camera.x) + (coords[i] as int) / 1000,
      tile.south + (coords[i + 1] as int) / 1000,
    );

    void overview() {
      paint
        ..color = _land
        ..style = PaintingStyle.fill;
      for (final polygon in scene.overview) {
        if (polygon.length < 6) continue;
        final longitude = polygon[0] / 100;
        final shift = _longitudeNear(longitude, camera.x) - longitude;
        final path = Path();
        for (var i = 0; i < polygon.length; i += 2) {
          final point = projectPosition(
            polygon[i] / 100 + shift,
            polygon[i + 1] / 100,
          );
          if (i == 0) {
            path.moveTo(point.dx, point.dy);
          } else {
            path.lineTo(point.dx, point.dy);
          }
        }
        canvas.drawPath(path..close(), paint);
      }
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
      _land,
      _water,
      Color(0xff4c626b),
      Color(0xff345877),
      Color(0xff65705d),
    ];
    bool drawDetail(IpMapScene detail) {
      final x = _longitudeNear(detail.center.longitude, camera.x) - camera.x;
      final y = IpMapPoint.projectLatitude(detail.center.latitude) - camera.y;
      final offset = math.sqrt(x * x + y * y);
      final zoomOpacity = (1 - (camera.span / IpMapScene.span - 1) / 1.4).clamp(
        0.0,
        1.0,
      );
      final distanceOpacity = (1 - offset / (IpMapScene.span * 1.2)).clamp(
        0.0,
        1.0,
      );
      final opacity = zoomOpacity * distanceOpacity;
      if (opacity <= .02) return false;
      final blend = opacity < .995;
      if (blend) {
        canvas.saveLayer(
          area,
          Paint()
            ..color = Color.from(alpha: opacity, red: 1, green: 1, blue: 1),
        );
      }
      paint
        ..style = PaintingStyle.fill
        ..color = _water;
      for (final tile in detail.tiles) {
        final west = _longitudeNear(tile.west, camera.x);
        final northWest = projectPosition(west, tile.south + 4);
        final southEast = projectPosition(west + 4, tile.south);
        canvas.drawRect(Rect.fromPoints(northWest, southEast), paint);
      }
      for (var layer = 0; layer < colors.length; layer++) {
        final polygon = layer < 2;
        paint
          ..color = colors[layer]
          ..style = polygon ? PaintingStyle.fill : PaintingStyle.stroke
          ..strokeWidth = layer == 4 ? 0.9 : 0.7
          ..strokeCap = StrokeCap.round;
        for (final tile in detail.tiles) {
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
      if (blend) canvas.restore();
      return opacity > .75;
    }

    if (departure case final from?) {
      overview();
      drawDetail(from);
    }
    final showLabels = drawDetail(scene);
    final labels = <({Offset point, String name, int rank})>[];
    for (final tile in showLabels ? scene.tiles : const <IpMapTile>[]) {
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

    final marker = stale ? const Color(0xffacbdcc) : const Color(0xff8ff6d2);
    canvas.drawCircle(center, 12, paint..color = marker.withValues(alpha: .15));
    canvas.drawCircle(center, 3, paint..color = marker);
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
    canvas.drawPath(pin, paint..color = marker);
    canvas.drawCircle(
      center.translate(0, -17),
      3.2,
      paint..color = const Color(0xff153331),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MapPainter oldDelegate) =>
      !identical(oldDelegate.scene, scene) ||
      !identical(oldDelegate.departure, departure) ||
      oldDelegate.stale != stale ||
      oldDelegate.camera.x != camera.x ||
      oldDelegate.camera.y != camera.y ||
      oldDelegate.camera.span != camera.span;
}
