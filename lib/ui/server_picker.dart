import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/controller.dart';
import '../core/models.dart';
import '../core/shared_entry.dart';
import '../core/subscriptions.dart';
import 'latency_badge.dart';
import 'share_entry.dart';

enum _EntryAction { share, delete }

class ServerPickerDialog extends StatelessWidget {
  const ServerPickerDialog({super.key, required this.vpn});

  final VpnController vpn;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: vpn,
    builder: (context, _) {
      final profiles = {
        for (final profile in vpn.profiles) profile.id: profile,
      };
      final subscriptions = vpn.subscriptions;
      final managedIds = {for (final sub in subscriptions) ...sub.profileIds};
      final rows = <Object>[
        for (final sub in subscriptions) ...[
          sub,
          for (final id in sub.profileIds) ?profiles[id],
        ],
        if (profiles.keys.any((id) => !managedIds.contains(id))) ...[
          'Standalone profiles',
          for (final profile in profiles.values)
            if (!managedIds.contains(profile.id)) profile,
        ],
      ];
      final maximum = MediaQuery.sizeOf(context).height * .55;
      return SimpleDialog(
        title: Row(
          children: [
            const Expanded(child: Text('Choose server')),
            IconButton(
              tooltip: 'Test all',
              onPressed: vpn.testingAllLatency
                  ? null
                  : () => unawaited(vpn.testAllLatencies()),
              icon: const Icon(Icons.speed_rounded),
            ),
          ],
        ),
        insetPadding: const EdgeInsets.all(12),
        children: [
          SizedBox(
            width: 420,
            height: (rows.length * 53.0).clamp(
              48.0,
              maximum > 48 ? maximum : 48.0,
            ),
            child: rows.isEmpty
                ? const Center(child: Text('No saved servers'))
                : ListView.builder(
                    padding: EdgeInsets.zero,
                    itemCount: rows.length,
                    itemBuilder: (context, index) => switch (rows[index]) {
                      final VpnProfile profile => _profileRow(context, profile),
                      final VpnSubscription subscription => _heading(
                        subscription.name,
                        index == 0,
                        _menu(
                          'Subscription actions for ${subscription.name}',
                          share: () => showShareEntry(
                            context,
                            SharedEntry.subscription(subscription),
                          ),
                          remove: () =>
                              _remove(context, subscription: subscription),
                        ),
                      ),
                      final String label => _heading(label, index == 0),
                      _ => const SizedBox.shrink(),
                    },
                  ),
          ),
        ],
      );
    },
  );

  Widget _heading(String label, bool first, [Widget? menu]) => Column(
    children: [
      if (!first) const Divider(height: 10),
      Padding(
        padding: const EdgeInsetsDirectional.only(start: 14, end: 8),
        child: SizedBox(
          height: 40,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              ?menu,
            ],
          ),
        ),
      ),
    ],
  );

  Widget _profileRow(BuildContext context, VpnProfile profile) => Padding(
    padding: const EdgeInsetsDirectional.only(start: 8, end: 8),
    child: Row(
      children: [
        Expanded(
          child: TextButton(
            onPressed: vpn.busy
                ? null
                : () => Navigator.pop(context, profile.id),
            child: Row(
              children: [
                Icon(
                  profile.id == vpn.selectedProfile?.id
                      ? Icons.check_rounded
                      : Icons.dns_outlined,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        profile.protocol.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Color(0xffa4b6c8),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        LatencyBadge(
          result: vpn.profileLatency(profile.id),
          onTest: () => unawaited(_test(context, profile)),
        ),
        _menu(
          'Profile actions for ${profile.name}',
          share: () => showShareEntry(context, SharedEntry.profile(profile)),
          remove: () => _remove(context, profile: profile),
        ),
      ],
    ),
  );

  Widget _menu(
    String tooltip, {
    required Future<void> Function() share,
    required Future<void> Function() remove,
  }) => PopupMenuButton<_EntryAction>(
    tooltip: tooltip,
    iconSize: 19,
    padding: EdgeInsets.zero,
    onSelected: (action) => unawaited(switch (action) {
      _EntryAction.share => share(),
      _EntryAction.delete => remove(),
    }),
    itemBuilder: (_) => [
      const PopupMenuItem(value: _EntryAction.share, child: Text('Share')),
      PopupMenuItem(
        value: _EntryAction.delete,
        enabled: !vpn.busy,
        child: const Text('Delete'),
      ),
    ],
  );

  Future<void> _test(BuildContext context, VpnProfile profile) async {
    final result = vpn.profileLatency(profile.id);
    if (result?.state == 'failed' || result?.state == 'unavailable') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Real Delay'),
          content: Text(result?.message ?? 'The HTTPS test did not succeed.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Retest'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    await vpn.testProfileLatency(profile.id);
  }

  Future<void> _remove(
    BuildContext context, {
    VpnProfile? profile,
    VpnSubscription? subscription,
  }) async {
    var removeProfiles = true;
    final name = profile?.name ?? subscription!.name;
    bool hasActiveProfile() {
      final active = vpn.connectionProfile?.id;
      return vpn.status.isConnected &&
          (profile != null
              ? active == profile.id
              : removeProfiles &&
                    subscription!.profileIds.contains(active) &&
                    !vpn.subscriptions.any(
                      (other) =>
                          other.id != subscription.id &&
                          other.profileIds.contains(active),
                    ));
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(
            profile == null ? 'Delete subscription' : 'Delete profile',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Delete “$name”?'),
              if (subscription != null)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Also delete its profiles'),
                  value: removeProfiles,
                  onChanged: (value) =>
                      update(() => removeProfiles = value ?? true),
                ),
              if (hasActiveProfile())
                const Text('This will disconnect the active VPN.'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      if (hasActiveProfile()) await vpn.disconnect();
      if (profile != null) {
        await vpn.deleteProfile(profile.id);
      } else {
        await vpn.deleteSubscription(
          subscription!.id,
          removeProfiles: removeProfiles,
        );
      }
    } on FormatException catch (error) {
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Could not delete'),
          content: Text(error.message.toString()),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    }
  }
}
