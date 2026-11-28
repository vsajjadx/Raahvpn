import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/controller.dart';
import '../core/host_environment.dart';
import '../core/models.dart';
import '../core/protocols.dart';
import 'widgets.dart';
import 'protection.dart';
import 'server_location.dart';

void _toast(BuildContext context, String text, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(text),
      backgroundColor: error ? const Color(0xffa84b42) : ink,
      behavior: SnackBarBehavior.floating,
    ),
  );
}

String _errorText(Object error) => error is FormatException
    ? error.message.toString()
    : 'Could not apply this change. Try again.';

bool _locked(VpnController vpn) =>
    !vpn.ready || vpn.busy || vpn.status.isConnected;

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.subtitle);
  final String title;
  final String subtitle;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 28),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: ink,
            fontSize: 26,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          subtitle,
          style: const TextStyle(color: muted, fontSize: 12, height: 1.9),
        ),
      ],
    ),
  );
}

class RoutingPage extends StatefulWidget {
  const RoutingPage({super.key, required this.vpn});
  final VpnController vpn;
  @override
  State<RoutingPage> createState() => _RoutingPageState();
}

class _RoutingPageState extends State<RoutingPage> {
  bool _saving = false;

  Future<void> _save(VpnSettings settings) async {
    if (_saving || _locked(widget.vpn)) return;
    setState(() => _saving = true);
    try {
      await widget.vpn.updateSettings(settings);
    } catch (error) {
      if (mounted) _toast(context, _errorText(error), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _addApp({bool manual = false}) async {
    if (_locked(widget.vpn) || _saving) return;
    final AppRule? app;
    if (manual) {
      app = await showDialog<AppRule>(
        context: context,
        builder: (_) => const _ManualAppDialog(),
      );
    } else {
      app = await showDialog<AppRule>(
        context: context,
        builder: (_) => _AppPicker(vpn: widget.vpn),
      );
    }
    if (app == null || !mounted) return;
    final appId = app.id.toLowerCase();
    if (widget.vpn.settings.apps.any(
      (entry) => entry.id.toLowerCase() == appId,
    )) {
      _toast(context, 'This app is already on the list.');
      return;
    }
    await _save(
      widget.vpn.settings.copyWith(apps: [...widget.vpn.settings.apps, app]),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.vpn,
    builder: (context, _) {
      final settings = widget.vpn.settings;
      final locked = _locked(widget.vpn) || _saving;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Heading(
            'App routing',
            'Choose which apps use the VPN tunnel.',
          ),
          if (locked && widget.vpn.status.isConnected) ...[
            const Notice(
              text: 'Disconnect before changing app routing.',
              icon: Icons.lock_outline_rounded,
            ),
            const SizedBox(height: 20),
          ],
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionTitle(
                  'Routing mode',
                  icon: Icons.alt_route_rounded,
                ),
                const SizedBox(height: 20),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.maxWidth < 620
                        ? constraints.maxWidth
                        : (constraints.maxWidth - 24) / 3;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _ModeCard(
                          width: width,
                          icon: Icons.public_rounded,
                          title: 'All apps',
                          subtitle: 'Device-wide tunnel',
                          selected: settings.routingMode == RoutingMode.all,
                          onTap: locked
                              ? null
                              : () => _save(
                                  settings.copyWith(
                                    routingMode: RoutingMode.all,
                                  ),
                                ),
                        ),
                        _ModeCard(
                          width: width,
                          icon: Icons.checklist_rounded,
                          title: 'Only selected apps',
                          subtitle: 'Other apps connect directly',
                          selected: settings.routingMode == RoutingMode.include,
                          onTap: locked
                              ? null
                              : () => _save(
                                  settings.copyWith(
                                    routingMode: RoutingMode.include,
                                  ),
                                ),
                        ),
                        _ModeCard(
                          width: width,
                          icon: Icons.call_split_rounded,
                          title: 'Except selected apps',
                          subtitle: 'Selected apps bypass the VPN',
                          selected: settings.routingMode == RoutingMode.exclude,
                          onTap: locked
                              ? null
                              : () => _save(
                                  settings.copyWith(
                                    routingMode: RoutingMode.exclude,
                                  ),
                                ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 20),
                Notice(
                  text: switch (settings.routingMode) {
                    RoutingMode.all => 'IPv4 and IPv6 traffic from all apps enters the tunnel. Advanced profile rules and local network bypass can create exceptions.',
                    RoutingMode.include => 'Only apps on this list use the VPN. Add at least one app before connecting.',
                    RoutingMode.exclude => 'Apps on this list connect directly. All other apps use the VPN.',
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: SectionTitle(
                        'Selected apps',
                        icon: Icons.apps_rounded,
                      ),
                    ),
                    Tag('${settings.apps.length} apps', color: muted),
                  ],
                ),
                const SizedBox(height: 12),
                if (settings.routingMode == RoutingMode.all)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 14),
                    child: Text(
                      'This list does not apply in All apps mode.',
                      style: TextStyle(fontSize: 12, color: muted, height: 1.8),
                    ),
                  ),
                if (settings.apps.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Column(
                      children: [
                        Icon(
                          Icons.add_to_photos_outlined,
                          size: 34,
                          color: muted,
                        ),
                        SizedBox(height: 12),
                        Text(
                          'No apps selected',
                          style: TextStyle(
                            color: ink,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        SizedBox(height: 6),
                        Text(
                          'Choose an app or enter its path manually.',
                          style: TextStyle(color: muted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ...settings.apps.map(
                  (app) => Container(
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: line)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: canvas,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            Icons.apps_rounded,
                            size: 19,
                            color: green,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                app.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12,
                                  color: ink,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                app.path ?? app.id,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Remove from list',
                          onPressed: locked
                              ? null
                              : () => _save(
                                  settings.copyWith(
                                    apps: settings.apps
                                        .where((entry) => entry.id != app.id)
                                        .toList(),
                                  ),
                                ),
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 17,
                            color: muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: locked ? null : () => _addApp(),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add app'),
                    ),
                    OutlinedButton.icon(
                      onPressed: locked ? null : () => _addApp(manual: true),
                      icon: const Icon(Icons.edit_outlined, size: 17),
                      label: const Text('Enter manually'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            'Android uses package IDs. Windows uses executable paths. Apps with multiple processes may need separate entries.',
            style: TextStyle(color: muted, fontSize: 11, height: 1.9),
          ),
        ],
      );
    },
  );
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.width,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    this.onTap,
  });
  final double width;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: Material(
      color: selected ? paleGreen : canvas,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? green.withValues(alpha: .4) : line),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 22, color: selected ? green : muted),
                  const Spacer(),
                  Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    size: 17,
                    color: selected ? green : muted,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  color: selected ? green : ink,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                subtitle,
                style: const TextStyle(fontSize: 10, color: muted, height: 1.6),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _AppPicker extends StatefulWidget {
  const _AppPicker({required this.vpn});
  final VpnController vpn;
  @override
  State<_AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<_AppPicker> {
  List<InstalledApp>? _apps;
  String _search = '';
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final apps = await widget.vpn.listApps();
      if (mounted) setState(() => _apps = apps);
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = 'Could not read installed apps. Enter an app manually.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final apps = _apps
        ?.where(
          (app) => '${app.name} ${app.id} ${app.path ?? ''}'
              .toLowerCase()
              .contains(_search.toLowerCase()),
        )
        .toList();
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: const Text('Select an app'),
      content: SizedBox(
        width: 480,
        height: 420,
        child: Column(
          children: [
            TextField(
              onChanged: (value) => setState(() => _search = value),
              decoration: const InputDecoration(
                hintText: 'Search apps…',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: _error != null
                  ? Center(
                      child: Text(
                        _error!,
                        style: const TextStyle(color: muted, height: 1.8),
                      ),
                    )
                  : apps == null
                  ? const Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : apps.isEmpty
                  ? Center(
                      child: Text(
                        widget.vpn.preview
                            ? 'Installed apps are unavailable in the web preview.'
                            : 'No apps found. Enter a path or package ID manually.',
                        style: const TextStyle(
                          color: muted,
                          fontSize: 12,
                          height: 1.8,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: apps.length,
                      itemBuilder: (context, index) {
                        final app = apps[index];
                        final exists = widget.vpn.settings.apps.any(
                          (item) => item.id == app.id,
                        );
                        return Material(
                          color: Colors.transparent,
                          child: ListTile(
                            leading: const Icon(Icons.apps_rounded, size: 20),
                            title: Text(
                              app.name,
                              style: const TextStyle(fontSize: 12),
                            ),
                            subtitle: Text(
                              app.path ?? app.id,
                              textDirection: TextDirection.ltr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10,
                                color: muted,
                              ),
                            ),
                            trailing: exists
                                ? const Icon(
                                    Icons.check_circle_outline_rounded,
                                    color: green,
                                    size: 18,
                                  )
                                : null,
                            enabled: !exists,
                            onTap: exists
                                ? null
                                : () => Navigator.pop(
                                    context,
                                    AppRule(
                                      id: app.id,
                                      name: app.name,
                                      path: app.path,
                                    ),
                                  ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _ManualAppDialog extends StatefulWidget {
  const _ManualAppDialog();
  @override
  State<_ManualAppDialog> createState() => _ManualAppDialogState();
}

class _ManualAppDialogState extends State<_ManualAppDialog> {
  final _name = TextEditingController();
  final _id = TextEditingController();
  late bool _android;
  String? _error;
  @override
  void initState() {
    super.initState();
    _android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  }

  @override
  void dispose() {
    _name.dispose();
    _id.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    try {
      if (isDesktopHost) {
        final result = await callDesktopHost('pickExecutable');
        final path = result is String
            ? result
            : result is Map
            ? result['path']?.toString()
            : null;
        if (path == null || path.isEmpty || !mounted) return;
        setState(() {
          _id.text = path;
          if (_name.text.trim().isEmpty) {
            _name.text = path.split(RegExp(r'[\\/]')).last;
          }
          _error = null;
        });
        return;
      }
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['exe'],
      );
      if (result == null || !mounted) return;
      final file = result.files.single;
      if (file.path == null) return;
      setState(() {
        _id.text = file.path!;
        if (_name.text.trim().isEmpty) _name.text = file.name;
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not select a file. Enter the path manually.',
        );
      }
    }
  }

  void _submit() {
    final id = _id.text.trim();
    final valid = _android
        ? RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$').hasMatch(id)
        : RegExp(r'^[A-Za-z]:[\\/].+\.exe$', caseSensitive: false).hasMatch(id);
    if (!valid) {
      setState(
        () => _error = _android
            ? 'Enter a valid package ID, such as org.telegram.messenger.'
            : 'Enter the full executable path, such as C:\\Apps\\Browser\\browser.exe.',
      );
      return;
    }
    Navigator.pop(
      context,
      AppRule(
        id: id,
        name: _name.text.trim().isEmpty
            ? id.split(RegExp(r'[\\/]')).last
            : _name.text.trim(),
        path: _android ? null : id,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    title: const Text('Add an app manually'),
    content: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (kIsWeb && !isDesktopHost) ...[
              DropdownButtonFormField<bool>(
                initialValue: _android,
                isExpanded: true,
                items: const [
                  DropdownMenuItem(
                    value: false,
                    child: Text('Windows executable'),
                  ),
                  DropdownMenuItem(value: true, child: Text('Android package')),
                ],
                onChanged: (value) => setState(() {
                  _android = value!;
                  _id.clear();
                  _error = null;
                }),
              ),
              const SizedBox(height: 18),
            ],
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Display name'),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _id,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: _android
                    ? 'Android package ID'
                    : 'Full executable path',
                hintText: _android
                    ? 'org.telegram.messenger'
                    : r'C:\Apps\Browser\browser.exe',
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (!_android && (!kIsWeb || isDesktopHost)) ...[
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: _pickFile,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                  label: const Text('Choose executable'),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: const TextStyle(
                  color: Color(0xffa84b42),
                  fontSize: 11,
                  height: 1.8,
                ),
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Add')),
    ],
  );
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.vpn});
  final VpnController vpn;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _dns;
  late final TextEditingController _mtu;
  bool _saving = false;
  @override
  void initState() {
    super.initState();
    _dns = TextEditingController(text: widget.vpn.settings.customDns);
    _mtu = TextEditingController(text: '${widget.vpn.settings.mtu}');
  }

  @override
  void dispose() {
    _dns.dispose();
    _mtu.dispose();
    super.dispose();
  }

  Future<void> _save(VpnSettings settings, {bool toast = false}) async {
    if (_saving || _locked(widget.vpn)) return;
    setState(() => _saving = true);
    try {
      await widget.vpn.updateSettings(settings);
      if (mounted && toast) _toast(context, 'Settings saved.');
    } catch (error) {
      if (mounted) _toast(context, _errorText(error), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveDns() async {
    final uri = Uri.tryParse(_dns.text.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      _toast(
        context,
        'Enter a valid HTTPS DNS URL without credentials, query parameters, or a fragment.',
        error: true,
      );
      return;
    }
    await _save(
      widget.vpn.settings.copyWith(
        customDns: _dns.text.trim(),
        dns: DnsProvider.custom,
      ),
      toast: true,
    );
  }

  Future<void> _saveMtu() async {
    final value = int.tryParse(_mtu.text.trim());
    if (value == null || value < 1280 || value > 9000) {
      _toast(context, 'MTU must be between 1280 and 9000.', error: true);
      return;
    }
    await _save(widget.vpn.settings.copyWith(mtu: value), toast: true);
  }

  Future<void> _openTimeZoneSettings() async {
    try {
      if (isDesktopHost) {
        await callDesktopHost('openTimeZoneSettings', {});
      } else {
        await const MethodChannel('dev.raah.vpn/control')
            .invokeMethod<void>('openTimeZoneSettings');
      }
    } catch (_) {
      if (mounted) {
        _toast(context, 'Could not open date and time settings.', error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.vpn,
    builder: (context, _) {
      final settings = widget.vpn.settings;
      final locked = _locked(widget.vpn) || _saving;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Heading(
            'Settings',
            'Configure DNS, tunneling, and network protection.',
          ),
          if (widget.vpn.status.isConnected) ...[
            const Notice(
              text: 'Disconnect to change DNS or routing settings.',
              icon: Icons.lock_outline_rounded,
            ),
            const SizedBox(height: 20),
          ],
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionTitle('Encrypted DNS', icon: Icons.dns_outlined),
                const SizedBox(height: 10),
                const Text(
                  'With standard profiles, apps send DNS queries over HTTPS through the VPN.',
                  style: TextStyle(fontSize: 11, height: 1.9, color: muted),
                ),
                const SizedBox(height: 20),
                DropdownButtonFormField<DnsProvider>(
                  initialValue: settings.dns,
                  isExpanded: true,
                  key: ValueKey(settings.dns),
                  decoration: const InputDecoration(labelText: 'DNS provider'),
                  items: const [
                    DropdownMenuItem(
                      value: DnsProvider.cloudflare,
                      child: Text('Cloudflare · 1.1.1.1'),
                    ),
                    DropdownMenuItem(
                      value: DnsProvider.quad9,
                      child: Text('Quad9 · 9.9.9.9'),
                    ),
                    DropdownMenuItem(
                      value: DnsProvider.custom,
                      child: Text('Custom DNS'),
                    ),
                  ],
                  onChanged: locked
                      ? null
                      : (value) => _save(settings.copyWith(dns: value)),
                ),
                if (settings.dns == DnsProvider.custom) ...[
                  const SizedBox(height: 20),
                  TextField(
                    controller: _dns,
                    enabled: !locked,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      labelText: 'DNS over HTTPS URL',
                      hintText: 'https://1.1.1.1/dns-query',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FilledButton.icon(
                      onPressed: locked ? null : _saveDns,
                      icon: const Icon(Icons.check_rounded, size: 17),
                      label: const Text('Save custom DNS'),
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                const Notice(
                  text: 'Strict routing sends imported DNS through the VPN. VPN server lookup uses a separate bootstrap resolver.',
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionTitle(
                  'Network and tunnel',
                  icon: Icons.tune_rounded,
                ),
                const SizedBox(height: 12),
                _SettingSwitch(
                  title: 'Tunnel IPv6',
                  subtitle: 'When disabled, the tunnel blocks IPv6 traffic.',
                  value: settings.ipv6,
                  onChanged: locked
                      ? null
                      : (value) => _save(settings.copyWith(ipv6: value)),
                ),
                const Divider(color: line, height: 1),
                _SettingSwitch(
                  title: 'Allow local network access',
                  subtitle: 'Local network traffic bypasses the tunnel.',
                  value: settings.bypassLan,
                  onChanged: locked
                      ? null
                      : (value) => _save(settings.copyWith(bypassLan: value)),
                ),
                const Divider(color: line, height: 1),
                _SettingSwitch(
                  title: 'Bypass Iranian traffic',
                  subtitle: 'Connect directly to Iranian domains, IP ranges, and recognized apps.',
                  value: settings.bypassIran,
                  onChanged: locked
                      ? null
                      : (value) => _save(settings.copyWith(bypassIran: value)),
                ),
                const Divider(color: line, height: 1),
                _SettingSwitch(
                  title: 'Strict routing',
                  subtitle: 'Routes application DNS through the VPN and blocks direct routes in imported profiles.',
                  value: settings.strictRoute,
                  onChanged: locked
                      ? null
                      : (value) => _save(settings.copyWith(strictRoute: value)),
                ),
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _mtu,
                        enabled: !locked,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        textDirection: TextDirection.ltr,
                        decoration: const InputDecoration(
                          labelText: 'MTU',
                          helperText: 'Default 1500. Range 1280–9000.',
                          helperMaxLines: 2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: OutlinedButton(
                        onPressed: locked ? null : _saveMtu,
                        child: const Text('Save MTU'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (isDesktopHost ||
              (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)) ...[
            const SizedBox(height: 20),
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionTitle(
                    'Device time zone',
                    icon: Icons.schedule_rounded,
                  ),
                  const SizedBox(height: 10),
                  if (widget.vpn.exitCountryCode case final country?)
                    Text(
                      'VPN exit country: ${exitCountryName(country)}',
                      style: const TextStyle(color: ink, fontSize: 12),
                    ),
                  const Text(
                    'Optional. Choose a time zone for your VPN location in system settings. The setting applies to the whole device.',
                    style: TextStyle(color: muted, fontSize: 12, height: 1.9),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton(
                      onPressed: _openTimeZoneSettings,
                      child: const Text('Open date and time settings'),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          ProtectionPanel(vpn: widget.vpn),
          const SizedBox(height: 20),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionTitle(
                  'Profile storage',
                  icon: Icons.lock_outline_rounded,
                ),
                SizedBox(height: 14),
                Text(
                  widget.vpn.preview
                      ? 'This preview keeps profiles in memory until you close the page. Exported profiles contain credentials.'
                      : 'The app stores profiles using secure system storage. Exported profiles contain credentials.',
                  style: TextStyle(color: muted, fontSize: 12, height: 1.9),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

class _SettingSwitch extends StatelessWidget {
  const _SettingSwitch({
    required this.title,
    required this.subtitle,
    required this.value,
    this.onChanged,
  });
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: ink,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                style: const TextStyle(color: muted, fontSize: 10, height: 1.8),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        Switch(
          value: value,
          onChanged: onChanged,
          activeThumbColor: green,
          activeTrackColor: paleGreen,
        ),
      ],
    ),
  );
}

class ProtocolsPage extends StatefulWidget {
  const ProtocolsPage({super.key, required this.vpn});
  final VpnController vpn;
  @override
  State<ProtocolsPage> createState() => _ProtocolsPageState();
}

class _ProtocolsPageState extends State<ProtocolsPage> {
  bool _unavailable(ProtocolInfo protocol) =>
      protocol.external ||
      (protocol.id == 'pptp' && !widget.vpn.capabilities.supportsPptp);
  String _filter = 'all';
  String _search = '';
  @override
  Widget build(BuildContext context) {
    final filtered = protocols.where((protocol) {
      final category = switch (_filter) {
        'link' => protocol.uri && !_unavailable(protocol),
        'advanced' => !protocol.uri && !_unavailable(protocol),
        'external' => _unavailable(protocol),
        _ => true,
      };
      return category &&
          '${protocol.name} ${protocol.note} ${protocol.id}'
              .toLowerCase()
              .contains(_search.toLowerCase());
    }).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Heading(
          'Protocols',
          'Find a protocol and its supported import formats.',
        ),
        const Notice(
          text: 'This build uses sing-box 1.14.4. JSON options depend on the engine build and are checked at connection time.',
          icon: Icons.hub_outlined,
        ),
        const SizedBox(height: 20),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                onChanged: (value) => setState(() => _search = value),
                decoration: const InputDecoration(
                  hintText: 'Search protocols…',
                  prefixIcon: Icon(Icons.search_rounded),
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final item in [
                    ('all', 'All'),
                    ('link', 'Link import'),
                    ('advanced', 'JSON config'),
                    ('external', 'Unavailable'),
                  ])
                    ChoiceChip(
                      label: Text(
                        item.$2,
                        style: const TextStyle(fontSize: 11),
                      ),
                      selected: _filter == item.$1,
                      onSelected: (_) => setState(() => _filter = item.$1),
                      selectedColor: paleGreen,
                      side: BorderSide(
                        color: _filter == item.$1
                            ? green.withValues(alpha: .3)
                            : line,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              if (filtered.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(
                    child: Text(
                      'No protocols match your search.',
                      style: TextStyle(color: muted),
                    ),
                  ),
                ),
              ...filtered.map(
                (protocol) => Container(
                  padding: const EdgeInsets.symmetric(vertical: 17),
                  decoration: const BoxDecoration(
                    border: Border(bottom: BorderSide(color: line)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: _unavailable(protocol) ? canvas : paleGreen,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Icon(
                          _unavailable(protocol)
                              ? Icons.extension_outlined
                              : Icons.hub_outlined,
                          color: _unavailable(protocol) ? muted : green,
                          size: 18,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              protocol.name,
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(
                                fontSize: 12,
                                color: ink,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              protocol.note.isNotEmpty
                                  ? protocol.note
                                  : 'Import a subscription link or JSON config',
                              style: const TextStyle(
                                color: muted,
                                fontSize: 10,
                                height: 1.8,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Tag(
                        protocol.id == 'tor'
                            ? 'Bundled'
                            : _unavailable(protocol)
                            ? 'Unavailable'
                            : protocol.uri
                            ? 'Link + JSON'
                            : 'JSON',
                        color: _unavailable(protocol) ? muted : green,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class LogsPage extends StatelessWidget {
  const LogsPage({super.key, required this.vpn});
  final VpnController vpn;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: vpn,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Heading(
          'Connection logs',
          'Review app and tunnel events from the current session.',
        ),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: SectionTitle(
                      'Events',
                      icon: Icons.receipt_long_outlined,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Export diagnostics',
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) =>
                          _DiagnosticsDialog(text: vpn.exportDiagnostics()),
                    ),
                    icon: const Icon(
                      Icons.ios_share_rounded,
                      size: 18,
                      color: green,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: vpn.logs.isEmpty ? null : vpn.clearLogs,
                    icon: const Icon(Icons.delete_outline_rounded, size: 16),
                    label: const Text('Clear', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (vpn.logs.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 50),
                  child: Center(
                    child: Text(
                      'No events to show.',
                      style: TextStyle(color: muted, fontSize: 12),
                    ),
                  ),
                ),
              ...vpn.logs.map(
                (log) => Container(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  decoration: const BoxDecoration(
                    border: Border(bottom: BorderSide(color: line)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        log.level == 'error'
                            ? Icons.error_outline_rounded
                            : Icons.check_circle_outline_rounded,
                        size: 17,
                        color: log.level == 'error'
                            ? const Color(0xffbd5146)
                            : green,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SelectableText(
                          log.message,
                          style: const TextStyle(
                            color: ink,
                            fontSize: 11,
                            height: 1.9,
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Text(
                        '${log.time.hour.toString().padLeft(2, '0')}:${log.time.minute.toString().padLeft(2, '0')}:${log.time.second.toString().padLeft(2, '0')}',
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(color: muted, fontSize: 10),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'The app keeps up to 200 events in memory.',
          style: TextStyle(color: muted, fontSize: 11, height: 1.8),
        ),
      ],
    ),
  );
}

class _DiagnosticsDialog extends StatefulWidget {
  const _DiagnosticsDialog({required this.text});
  final String text;
  @override
  State<_DiagnosticsDialog> createState() => _DiagnosticsDialogState();
}

class _DiagnosticsDialogState extends State<_DiagnosticsDialog> {
  bool _saving = false;
  String? _error;
  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.text));
      if (mounted) _toast(context, 'Diagnostics copied.');
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not copy diagnostics.');
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final date = DateTime.now().toIso8601String().split('T').first;
      final result = await FilePicker.platform.saveFile(
        dialogTitle: 'Save diagnostics',
        fileName: 'raah-diagnostics-$date.json',
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: Uint8List.fromList(utf8.encode(widget.text)),
      );
      if (result != null && mounted) _toast(context, 'Diagnostics saved.');
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not save the file. You can still copy the report.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    scrollable: true,
    actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
    title: const Text('Export diagnostics'),
    content: SizedBox(
      width: 620,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Notice(
            text: 'The report includes app status and connection events with credentials and sensitive addresses redacted.',
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: canvas,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(
              widget.text,
              textDirection: TextDirection.ltr,
              style: const TextStyle(color: ink, fontSize: 11, height: 1.7),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: const TextStyle(color: Color(0xffa84b42), fontSize: 11),
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      OutlinedButton.icon(
        onPressed: _saving ? null : _copy,
        icon: const Icon(Icons.copy_rounded, size: 17),
        label: const Text('Copy report'),
      ),
      FilledButton.icon(
        onPressed: _saving ? null : _save,
        icon: const Icon(Icons.download_rounded, size: 17),
        label: const Text('Save JSON'),
      ),
    ],
  );
}
