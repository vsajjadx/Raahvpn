import 'package:material_ui/material_ui.dart';

import '../core/controller.dart';
import '../core/shared_entry.dart';
import '../core/subscriptions.dart';
import '../core/subscription_fetcher.dart';
import 'share_entry.dart';
import 'widgets.dart';
import 'library_page_controls.dart';

Future<({String name, String url})?> showSubscriptionDialog(
  BuildContext context, {
  VpnSubscription? subscription,
}) => showDialog<({String name, String url})>(
  context: context,
  builder: (_) => _SubscriptionDialog(subscription: subscription),
);

class SubscriptionsPage extends StatefulWidget {
  const SubscriptionsPage({super.key, required this.vpn});
  final VpnController vpn;
  @override
  State<SubscriptionsPage> createState() => _SubscriptionsPageState();
}

class _SubscriptionsPageState extends State<SubscriptionsPage> {
  bool _working = false;
  int _page = 0;
  bool get _busy => !widget.vpn.ready || widget.vpn.busy || _working;
  bool get _locked => _busy || widget.vpn.status.isConnected;

  void _message(String text, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        behavior: SnackBarBehavior.floating,
        backgroundColor: error ? const Color(0xffa84b42) : ink,
      ),
    );
  }

  Future<void> _run(
    Future<void> Function() operation,
    String success, {
    bool allowConnected = false,
  }) async {
    if (_busy || (!allowConnected && widget.vpn.status.isConnected)) return;
    setState(() => _working = true);
    try {
      await operation();
      if (mounted) _message(success);
    } catch (error) {
      if (mounted) {
        _message(
          error is FormatException
              ? error.message.toString()
              : 'Could not fetch or save the subscription.',
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _edit([VpnSubscription? subscription]) async {
    if (_busy || (subscription != null && widget.vpn.status.isConnected)) {
      return;
    }
    final result = await showSubscriptionDialog(
      context,
      subscription: subscription,
    );
    if (!mounted || result == null) return;
    await _run(
      () async {
        if (subscription == null) {
          await widget.vpn.addSubscription(name: result.name, url: result.url);
        } else {
          await widget.vpn.editSubscription(
            subscription.id,
            name: result.name,
            url: result.url,
          );
        }
      },
      subscription == null ? 'Subscription added.' : 'Subscription updated.',
      allowConnected: subscription == null,
    );
  }

  Future<void> _delete(VpnSubscription subscription) async {
    if (_locked) return;
    bool removeProfiles = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 12,
          ),
          scrollable: true,
          title: const Text('Remove subscription'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Remove “${subscription.name}”?',
                  style: const TextStyle(height: 1.9),
                ),
                const SizedBox(height: 14),
                Material(
                  color: Colors.transparent,
                  child: CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Also remove profiles from this subscription',
                      style: TextStyle(fontSize: 12),
                    ),
                    value: removeProfiles,
                    onChanged: (value) =>
                        update(() => removeProfiles = value ?? true),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(
      () => widget.vpn.deleteSubscription(
        subscription.id,
        removeProfiles: removeProfiles,
      ),
      'Subscription removed.',
    );
  }

  String _date(DateTime? value) {
    if (value == null) return 'Never';
    final date = value.toLocal();
    return '${date.year}/${date.month.toString().padLeft(2, '0')}/${date.day.toString().padLeft(2, '0')} · ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  String _host(String url) => Uri.tryParse(url)?.host ?? 'Invalid URL';

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.vpn,
    builder: (context, _) {
      final subscriptions = widget.vpn.subscriptions;
      const pageSize = 16;
      final pages = (subscriptions.length / pageSize).ceil();
      final current = pages == 0 ? 0 : _page.clamp(0, pages - 1);
      final locked = _locked;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Subscriptions',
            style: TextStyle(
              color: ink,
              fontSize: 26,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Fetch and update profiles from a provider’s HTTPS URL.',
            style: TextStyle(color: muted, fontSize: 12, height: 1.9),
          ),
          const SizedBox(height: 24),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: _busy || widget.vpn.preview ? null : () => _edit(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add subscription'),
              ),
              OutlinedButton.icon(
                onPressed: locked || widget.vpn.preview || subscriptions.isEmpty
                    ? null
                    : () => _run(
                        widget.vpn.refreshAllSubscriptions,
                        'Subscriptions refreshed.',
                      ),
                icon: const Icon(Icons.sync_rounded, size: 18),
                label: const Text('Refresh all'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (widget.vpn.preview) ...[
            const Notice(
              text: 'Subscription fetching is available in the Android and Windows apps.',
            ),
            const SizedBox(height: 16),
          ],
          if (widget.vpn.status.isConnected) ...[
            const Notice(
              text: 'Disconnect before editing or removing subscriptions.',
              icon: Icons.lock_outline_rounded,
            ),
            const SizedBox(height: 16),
          ],
          if (_working || widget.vpn.subscriptionsBusy) ...[
            const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 18),
          ],
          if (subscriptions.isEmpty)
            const Panel(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 36),
                child: Column(
                  children: [
                    Icon(Icons.rss_feed_rounded, color: green, size: 38),
                    SizedBox(height: 18),
                    Text(
                      'No subscriptions yet',
                      style: TextStyle(
                        color: ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 10),
                    Text(
                      'Add your provider’s subscription URL. Import individual server links from Servers.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: muted, fontSize: 12, height: 1.9),
                    ),
                  ],
                ),
              ),
            ),
          if (pages > 1)
            LibraryPageControls(
              page: current,
              count: pages,
              onChanged: (page) => setState(() => _page = page),
            ),
          for (final subscription
              in subscriptions.skip(current * pageSize).take(pageSize)) ...[
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: paleGreen,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: const Icon(
                          Icons.rss_feed_rounded,
                          color: green,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              subscription.name,
                              style: const TextStyle(
                                color: ink,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 7),
                            Text(
                              _host(subscription.url),
                              textDirection: TextDirection.ltr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: muted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Subscription options',
                        onSelected: (action) {
                          switch (action) {
                            case 'share':
                              showShareEntry(
                                context,
                                SharedEntry.subscription(subscription),
                              );
                            case 'edit':
                              _edit(subscription);
                            case 'delete':
                              _delete(subscription);
                          }
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'share',
                            child: Text('Share subscription'),
                          ),
                          PopupMenuItem(
                            value: 'edit',
                            enabled: !locked,
                            child: const Text('Edit name and URL'),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            enabled: !locked,
                            child: const Text('Remove subscription'),
                          ),
                        ],
                        icon: const Icon(
                          Icons.more_horiz_rounded,
                          size: 20,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Tag('${subscription.profileIds.length} profiles'),
                      if (subscription.usage case final usage?)
                        Tag(usage.label),
                      Text(
                        'Last updated: ${_date(subscription.lastUpdated)}',
                        style: const TextStyle(color: muted, fontSize: 10),
                      ),
                    ],
                  ),
                  if (subscription.lastError != null &&
                      subscription.lastError!.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Notice(
                      text: subscription.lastError!.replaceAll(
                        RegExp(r'https?://\S+'),
                        'Subscription URL',
                      ),
                      error: true,
                    ),
                  ],
                  const SizedBox(height: 14),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: locked || widget.vpn.preview
                          ? null
                          : () => _run(
                              () => widget.vpn.refreshSubscription(
                                subscription.id,
                              ),
                              'Subscription updated.',
                            ),
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: const Text(
                        'Refresh profiles',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
          const SizedBox(height: 8),
          const Text(
            'Subscription URLs can contain credentials. The list shows only the host. Refresh subscriptions when you want to fetch updates.',
            style: TextStyle(color: muted, fontSize: 11, height: 1.9),
          ),
        ],
      );
    },
  );
}

class _SubscriptionDialog extends StatefulWidget {
  const _SubscriptionDialog({this.subscription});
  final VpnSubscription? subscription;
  @override
  State<_SubscriptionDialog> createState() => _SubscriptionDialogState();
}

class _SubscriptionDialogState extends State<_SubscriptionDialog> {
  late final TextEditingController _name;
  late final TextEditingController _url;
  String? _error;
  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.subscription?.name ?? '');
    _url = TextEditingController(
      text: widget.subscription?.sourceUrl ?? widget.subscription?.url ?? '',
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  void _save() {
    final raw = _url.text.trim();
    try {
      final url = validateSubscriptionUrl(raw);
      final suppliedName = _name.text.trim();
      final name = suppliedName.isNotEmpty
          ? suppliedName
          : subscriptionDisplayName(Uri.parse(raw));
      Navigator.pop(context, (name: name, url: url.toString()));
    } on FormatException catch (error) {
      setState(() => _error = error.message.toString());
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    title: Text(
      widget.subscription == null ? 'Add subscription' : 'Edit subscription',
    ),
    content: SizedBox(
      width: 470,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _name,
              decoration: const InputDecoration(
                labelText: 'Subscription name (optional)',
              ),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _url,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Subscription HTTPS URL',
                hintText: 'https://provider.example/subscription',
              ),
              onSubmitted: (_) => _save(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 14),
              Text(
                _error!,
                style: const TextStyle(
                  color: Color(0xffa84b42),
                  fontSize: 11,
                  height: 1.9,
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
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );
}
