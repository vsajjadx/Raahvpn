import 'package:material_ui/material_ui.dart';

import '../core/ip_map_data.dart';
import '../core/models.dart';
import '../core/runtime_types.dart';
import '../core/subscription_response.dart';
import 'ip_location_map.dart';
import 'server_location.dart';
import 'subscription_meter.dart';

const windowsCanvas = Color(0xff10161f);

class WindowsConnection extends StatelessWidget {
  const WindowsConnection({
    super.key,
    required this.status,
    required this.elapsed,
    required this.profile,
    required this.onPower,
    required this.onChoose,
    this.latency,
    this.fastestAction,
    this.subscriptionUsage,
    this.diagnostic,
    this.exitCountryCode,
    this.exitIpAddress,
    this.publicIp,
    this.publicMap,
    this.exitMap,
    this.onReleaseNetwork,
  });

  final Widget? latency;
  final Widget? fastestAction;
  final SubscriptionUsage? subscriptionUsage;
  final String? diagnostic;
  final String? exitCountryCode;
  final String? exitIpAddress;
  final Future<String?>? publicIp;
  final Future<IpMapScene?>? publicMap;
  final IpMapScene? exitMap;
  final VpnStatus status;
  final String elapsed;
  final VpnProfile? profile;
  final VoidCallback? onPower;
  final VoidCallback? onChoose;
  final VoidCallback? onReleaseNetwork;

  @override
  Widget build(BuildContext context) {
    final connected = status.isConnected;
    final location = connected && profile != null
        ? resolveServerLocation(profile!, exitCountryCode: exitCountryCode)
        : null;
    final accent = switch (status.state) {
      'connected' => const Color(0xff78efc8),
      'connecting' || 'disconnecting' => const Color(0xff9cccff),
      'error' => const Color(0xffffa69c),
      _ => const Color(0xffa4b6c8),
    };
    final stateLabel = switch (status.state) {
      'error' || 'disconnected' when status.trafficBlocked => 'Traffic blocked',
      'connecting' => 'Connecting…',
      'disconnecting' => 'Disconnecting…',
      'error' => 'Connection failed',
      _ => null,
    };
    final powerLabel = switch (status.state) {
      'connected' => 'Disconnect',
      'connecting' => 'Cancel connection',
      'disconnecting' => 'Disconnecting',
      _ => profile == null ? 'Add profile' : 'Connect',
    };
    final foreground = connected ? const Color(0xfff1f5fb) : accent;
    Widget readout(String text, {Color? color}) => Text(
      text,
      style: TextStyle(color: color ?? foreground, fontSize: 12, height: 1.18),
    );
    Widget details(String? address) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        if (stateLabel != null)
          Text(
            stateLabel,
            style: TextStyle(
              color: accent,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
        if (connected && status.startedAt != null)
          readout(elapsed, color: accent),
        if (connected && latency != null) latency!,
        if (location?.verified == true) readout(location!.label, color: accent),
        if (address != null)
          readout(connected ? 'VPN IP  $address' : 'Public IP  $address'),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedContainer(
          key: const ValueKey('connection-card'),
          duration: const Duration(milliseconds: 220),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accent.withValues(alpha: .24)),
            gradient: LinearGradient(
              begin: Alignment.bottomLeft,
              end: Alignment.topRight,
              colors: [
                const Color(0xff171f2a),
                connected ? const Color(0xff17433e) : const Color(0xff23364d),
              ],
            ),
          ),
          child: CountryFlagBackdrop(
            location: location,
            child: CustomPaint(
              painter: _SignalContours(accent),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 118),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: subscriptionUsage == null ? 14 : 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child:
                                status.state == 'disconnected' &&
                                    publicIp != null
                                ? FutureBuilder<String?>(
                                    future: publicIp,
                                    builder: (context, snapshot) => details(
                                      snapshot.connectionState ==
                                              ConnectionState.done
                                          ? snapshot.data
                                          : null,
                                    ),
                                  )
                                : details(connected ? exitIpAddress : null),
                          ),
                          const SizedBox(width: 10),
                          SizedBox.square(
                            dimension: 62,
                            child: IconButton(
                              tooltip: powerLabel,
                              style: IconButton.styleFrom(
                                backgroundColor: connected
                                    ? Colors.transparent
                                    : const Color(0xfff18b93),
                                foregroundColor: const Color(0xff122735),
                                disabledBackgroundColor: const Color(
                                  0xff2c3d50,
                                ),
                                disabledForegroundColor: const Color(
                                  0xffaec2d9,
                                ),
                              ),
                              onPressed: onPower,
                              icon: status.isBusy
                                  ? SizedBox.square(
                                      dimension: 22,
                                      child: CircularProgressIndicator(
                                        color: onPower == null
                                            ? accent
                                            : const Color(0xff122735),
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : connected
                                  ? const SizedBox.square(
                                      key: ValueKey('connected-shield'),
                                      dimension: 53,
                                      child: CustomPaint(
                                        painter: _ConnectedShield(),
                                      ),
                                    )
                                  : const Icon(
                                      Icons.power_settings_new_rounded,
                                      size: 32,
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (subscriptionUsage case final usage?)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                        child: SubscriptionMeter(usage: usage),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (fastestAction case final action?) ...[
          const SizedBox(height: 8),
          action,
        ],
        if (diagnostic case final message?)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              message,
              style: const TextStyle(
                color: Color(0xffffa69c),
                fontSize: 11,
                height: 1.28,
              ),
            ),
          ),
        if (onReleaseNetwork != null)
          TextButton(
            onPressed: onReleaseNetwork,
            child: const Text('Allow internet without VPN'),
          ),
        const SizedBox(height: 10),
        Tooltip(
          message: profile == null ? 'Import a profile' : 'Choose server',
          child: Material(
            color: const Color(0xff18222e),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Color(0xff2b3949)),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onChoose,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 8,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 33),
                  child: Row(
                    children: [
                      if (location != null)
                        IconTheme(
                          data: IconThemeData(color: accent),
                          child: ServerFlag(location: location, size: 28),
                        )
                      else
                        Icon(
                          profile == null
                              ? Icons.add_rounded
                              : Icons.public_rounded,
                          color: accent,
                          size: 24,
                        ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              profile?.name ?? 'Add profile',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xffe6edf6),
                                fontSize: 14,
                                height: 1.1,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (profile case final activeProfile?)
                              Text(
                                activeProfile.protocol.toUpperCase(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xffa4b6c8),
                                  fontSize: 10,
                                  height: 1.4,
                                  letterSpacing: .7,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (onChoose != null)
                        const Icon(
                          Icons.expand_more_rounded,
                          color: Color(0xffa4b6c8),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        FutureBuilder<IpMapScene?>(
          future: publicMap,
          builder: (context, snapshot) {
            final scene = connected
                ? exitMap
                : status.state == 'disconnected' &&
                      !status.trafficBlocked &&
                      snapshot.connectionState == ConnectionState.done
                ? snapshot.data
                : null;
            return IpLocationMap(scene: scene);
          },
        ),
      ],
    );
  }
}

class _ConnectedShield extends CustomPainter {
  const _ConnectedShield();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 54, size.height / 54);
    final shield = Path()
      ..moveTo(25, 3)
      ..quadraticBezierTo(27, 2, 29, 3)
      ..quadraticBezierTo(38, 8, 47, 9)
      ..quadraticBezierTo(49, 9.5, 49, 12)
      ..lineTo(48, 26)
      ..quadraticBezierTo(47, 41, 29, 51)
      ..quadraticBezierTo(27, 52, 25, 51)
      ..quadraticBezierTo(7, 41, 6, 26)
      ..lineTo(5, 12)
      ..quadraticBezierTo(5, 9.5, 7, 9)
      ..quadraticBezierTo(16, 8, 25, 3)
      ..close();
    canvas.drawShadow(shield, const Color(0xff081c17), 4, false);
    canvas.drawPath(
      shield,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xffb3ffe1), Color(0xff57d6aa)],
        ).createShader(const Rect.fromLTWH(5, 2, 44, 50)),
    );
    canvas.drawPath(
      shield,
      Paint()
        ..color = const Color(0xffb9ffe5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1,
    );
    canvas.drawPath(
      Path()
        ..moveTo(17, 27)
        ..lineTo(24, 34)
        ..lineTo(37, 21),
      Paint()
        ..color = const Color(0xff10382c)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 4,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ConnectedShield oldDelegate) => false;
}

class _SignalContours extends CustomPainter {
  const _SignalContours(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color.withValues(alpha: .15)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (var offset = 0.0; offset <= 60; offset += 12) {
      final right = size.width + offset;
      canvas.drawPath(
        Path()
          ..moveTo(right - 154, size.height)
          ..cubicTo(
            right - 110,
            size.height - 3,
            right - 112,
            50,
            right - 71,
            26,
          )
          ..quadraticBezierTo(right - 43, 10, right - 40, -10),
        stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_SignalContours oldDelegate) => oldDelegate.color != color;
}
