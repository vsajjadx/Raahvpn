import 'package:material_ui/material_ui.dart';

import '../core/subscription_response.dart';

class SubscriptionMeter extends StatelessWidget {
  const SubscriptionMeter({super.key, required this.usage});

  final SubscriptionUsage usage;

  static const _mint = Color(0xff65e2be);
  static const _amber = Color(0xffffcf76);
  static const _red = Color(0xffff6978);

  @override
  Widget build(BuildContext context) {
    final total = usage.totalBytes;
    final knownTotal = total != null && total > 0;
    final fraction = knownTotal
        ? (usage.usedBytes / total).clamp(0.0, 1.0)
        : 0.0;
    final used = SubscriptionUsage.formatBytes(usage.usedBytes);
    final remaining = knownTotal
        ? SubscriptionUsage.formatBytes(
            (total - usage.usedBytes).clamp(0, total),
          )
        : '—';
    final limit = knownTotal ? SubscriptionUsage.formatBytes(total) : '—';

    Widget readout(String label, String value, Alignment alignment) => Expanded(
      child: Align(
        alignment: alignment,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text.rich(
            TextSpan(
              text: '$label ',
              children: [
                TextSpan(
                  text: value,
                  style: const TextStyle(
                    color: Color(0xfff0f5fa),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            maxLines: 1,
            style: const TextStyle(
              color: Color(0xffb4c6d6),
              fontSize: 10,
              height: 1.3,
            ),
          ),
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 5),
      decoration: BoxDecoration(
        color: const Color(0xd9121c27),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            label: 'Subscription data used',
            value: knownTotal ? '${(fraction * 100).round()}%' : used,
            child: ExcludeSemantics(
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: fraction),
                duration: const Duration(milliseconds: 400),
                curve: Curves.easeOutCubic,
                builder: (context, progress, _) {
                  final color = progress < .68
                      ? Color.lerp(_mint, _amber, progress / .68)!
                      : Color.lerp(_amber, _red, (progress - .68) / .32)!;
                  return LinearProgressIndicator(
                    value: progress,
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(4),
                    backgroundColor: const Color(0xff314255),
                    valueColor: AlwaysStoppedAnimation(color),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            textDirection: TextDirection.ltr,
            spacing: 4,
            children: [
              readout('Used', used, Alignment.centerLeft),
              readout('Remaining', remaining, Alignment.center),
              readout('Total', limit, Alignment.centerRight),
            ],
          ),
        ],
      ),
    );
  }
}
