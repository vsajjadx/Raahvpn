import 'package:material_ui/material_ui.dart';

import '../core/controller.dart';
import '../core/profile_files.dart';
import 'widgets.dart';

class ProfileStoragePanel extends StatefulWidget {
  const ProfileStoragePanel({super.key, required this.vpn});

  final VpnController vpn;

  @override
  State<ProfileStoragePanel> createState() => _ProfileStoragePanelState();
}

class _ProfileStoragePanelState extends State<ProfileStoragePanel> {
  bool _working = false;

  Future<void> _run({required bool importing}) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      if (importing) {
        final file = await chooseProfileFile(backupOnly: true);
        if (file == null || !mounted) return;
        final added = await widget.vpn.restoreBackup(file.bytes);
        _message(backupImportMessage(added));
      } else if (await saveProfileBackup(await widget.vpn.exportBackup())) {
        _message('Backup ZIP saved.');
      }
    } on FormatException catch (error) {
      _message(error.message.toString());
    } catch (_) {
      _message(
        importing ? 'Could not import the ZIP.' : 'Could not export the ZIP.',
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final vpn = widget.vpn;
    final enabled =
        vpn.ready && vpn.bootError == null && !vpn.busy && !_working;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionTitle(
            'Profile storage',
            icon: Icons.folder_zip_outlined,
          ),
          const SizedBox(height: 10),
          const Text(
            'Transfer all profiles and subscriptions in one ZIP. Import adds to your library. Keep the ZIP private because it contains credentials.',
            style: TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: enabled ? () => _run(importing: true) : null,
                child: const Text('Import ZIP'),
              ),
              OutlinedButton(
                onPressed: enabled ? () => _run(importing: false) : null,
                child: const Text('Export ZIP'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String backupImportMessage(({int profiles, int subscriptions}) added) =>
    'Backup imported. Added ${added.profiles} profile(s) and ${added.subscriptions} subscription(s).';
