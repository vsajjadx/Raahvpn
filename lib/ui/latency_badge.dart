import 'package:material_ui/material_ui.dart';

import '../core/latency.dart';

class LatencyBadge extends StatelessWidget {
  const LatencyBadge({
    super.key,
    required this.result,
    required this.onTest,
    this.connected = false,
  });
  final LatencyResult? result;
  final VoidCallback? onTest;
  final bool connected;
  @override
  Widget build(BuildContext context) {
    final busy = result?.state == 'testing';
    final color = result?.successful == true
        ? const Color(0xff78dfba)
        : result?.state == 'failed'
        ? const Color(0xffffa69c)
        : const Color(0xff9dabb8);
    final label = switch (result?.state) {
      'ok' => '${result!.milliseconds} ms',
      'testing' => 'Testing…',
      'failed' => connected ? 'HTTPS failed' : 'Failed',
      'unavailable' => 'N/A',
      _ => 'Test',
    };
    return Tooltip(
      message:
          result?.message ??
          (connected
              ? 'Real delay: HTTPS through the active VPN outbound. Tap to test again.'
              : 'Real delay: HTTPS through this configuration. The active VPN is not changed.'),
      child: TextButton.icon(
        onPressed: busy ? null : onTest,
        style: TextButton.styleFrom(
          foregroundColor: color,
          disabledForegroundColor: color,
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
        ),
        icon: busy
            ? const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              )
            : const Icon(Icons.speed_rounded, size: 14),
        label: Text(label, style: const TextStyle(fontSize: 11)),
      ),
    );
  }
}
