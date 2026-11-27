import 'package:material_ui/material_ui.dart';

import '../core/controller.dart';
import '../core/models.dart';
import 'widgets.dart';

class ProtectionPanel extends StatefulWidget {
  const ProtectionPanel({super.key, required this.vpn});
  final VpnController vpn;
  @override
  State<ProtectionPanel> createState() => _ProtectionPanelState();
}

class _ProtectionPanelState extends State<ProtectionPanel>
    with WidgetsBindingObserver {
  bool _busy = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) _refresh();
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.vpn.refreshProtection();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not read network protection status. Try again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _loading = false;
        });
      }
    }
  }

  Future<void> _toggle(bool enabled) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.vpn.setProtection(enabled);
      await widget.vpn.refreshProtection();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is FormatException ? error.message.toString() : 'Could not confirm the change. Check the protection status again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openSettings() async {
    try {
      await widget.vpn.openProtectionSettings();
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not open system VPN settings.');
      }
    }
  }

  String _stateLabel(Object? value, {bool available = true}) =>
      !available || value is! bool
      ? 'Unknown'
      : value
      ? 'On'
      : 'Off';

  Widget _flag(String title, Object? value, {bool available = true}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(title, style: const TextStyle(fontSize: 12, color: ink)),
        ),
        const SizedBox(width: 12),
        Tag(
          _stateLabel(value, available: available),
          color: available && value == true ? green : muted,
          dot: true,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.vpn,
    builder: (context, _) {
      final protection = widget.vpn.protection;
      final supported = protection['supported'] == true;
      final android = protection['mode'] == 'android';
      final wfp = protection['mode'] == 'wfp';
      final available = protection['statusAvailable'] == true;
      final enabled = protection['enabled'] == true;
      final fullTunnel =
          widget.vpn.settings.routingMode == RoutingMode.all &&
          !widget.vpn.settings.bypassLan;
      return Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: SectionTitle(
                    'Network protection',
                    icon: Icons.shield_outlined,
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh protection status',
                  onPressed: _busy ? null : _refresh,
                  icon: const Icon(
                    Icons.refresh_rounded,
                    size: 18,
                    color: muted,
                  ),
                ),
              ],
            ),
            if (_loading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(minHeight: 2),
            ],
            const SizedBox(height: 10),
            if (!_loading && !supported)
              Notice(
                text:
                    protection['message']?.toString() ??
                    'Persistent network protection is unavailable here.',
              ),
            if (supported && android) ...[
              const Text(
                'Manage Always-on VPN and Block connections without VPN in Android’s VPN settings.',
                style: TextStyle(color: muted, fontSize: 12, height: 1.9),
              ),
              const SizedBox(height: 10),
              _flag(
                'Always-on VPN',
                protection['alwaysOnEnabled'],
                available: available,
              ),
              const Divider(color: line, height: 1),
              _flag(
                'Block connections without VPN',
                protection['lockdownEnabled'],
                available: available,
              ),
              const SizedBox(height: 12),
              if (!available)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Notice(
                    text: 'Check Android’s VPN settings for the status of these options.',
                  ),
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _openSettings,
                  icon: const Icon(Icons.open_in_new_rounded, size: 17),
                  label: const Text('Open Android VPN settings'),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                protection['restartProfileStored'] == true
                    ? 'The restart profile is secured with an Android Keystore key.'
                    : 'After connecting, the app saves an encrypted restart profile. Disconnecting manually removes it.',
                style: const TextStyle(color: muted, fontSize: 10, height: 1.9),
              ),
              const SizedBox(height: 14),
              const Notice(
                text: 'Blocking connections without VPN can also block apps excluded from the tunnel.',
              ),
            ],
            if (supported && wfp) ...[
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Block internet outside VPN',
                          style: TextStyle(
                            color: ink,
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 7),
                        const Text(
                          'Windows Filtering Platform rules stay active after the VPN engine closes.',
                          style: TextStyle(
                            color: muted,
                            fontSize: 10,
                            height: 1.9,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Switch(
                    value: enabled,
                    onChanged:
                        !available ||
                            _busy ||
                            widget.vpn.busy ||
                            protection['canToggle'] != true ||
                            (!enabled && widget.vpn.status.isConnected) ||
                            (!enabled && !fullTunnel)
                        ? null
                        : _toggle,
                    activeThumbColor: green,
                    activeTrackColor: paleGreen,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _flag(
                'Windows protection',
                protection['enabled'],
                available: available,
              ),
              if (!fullTunnel && !enabled)
                const Notice(
                  text: 'Choose All apps and turn off local network access to enable protection.',
                ),
              if (fullTunnel && !enabled && widget.vpn.status.isConnected)
                const Notice(
                  text: 'Disconnect, enable protection, then reconnect.',
                ),
              if (enabled)
                const Notice(
                  text: 'Internet access outside the VPN stays blocked after disconnecting. Turn protection off here to restore direct access.',
                ),
            ],
            if (supported && !android && !wfp && protection['message'] != null)
              Notice(text: protection['message'].toString()),
            if (_error != null) ...[
              const SizedBox(height: 14),
              Notice(text: _error!, error: true),
            ],
            if (_busy && !_loading) ...[
              const SizedBox(height: 14),
              const LinearProgressIndicator(minHeight: 2),
            ],
          ],
        ),
      );
    },
  );
}
