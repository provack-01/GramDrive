import 'package:material_ui/material_ui.dart';

import '../drive/phone_backup.dart';
import '../drive/phone_plan.dart';
import 'media_actions.dart';
import 'sections.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// Settings for backing up this phone's pictures and videos.
class PhoneBackupCard extends StatefulWidget {
  const PhoneBackupCard({super.key, required this.backup});
  final PhoneBackup backup;

  @override
  State<PhoneBackupCard> createState() => _PhoneBackupCardState();
}

class _PhoneBackupCardState extends State<PhoneBackupCard> {
  PhoneBackup get b => widget.backup;
  String _progress = '';
  bool _planning = false;

  Future<void> _toggle(bool on) async {
    if (on) {
      if (!await b.requestAccess()) {
        if (mounted) toast(context, 'Allow access to photos in the phone settings first.');
        return;
      }
      if (b.albumIds.isEmpty) {
        // Start with the camera, the one almost everybody wants.
        final albums = await b.listAlbums();
        for (final a in albums.where((a) => a.name.toLowerCase() == 'camera')) {
          b.albumIds.add(a.id);
          b.albumNames[a.id] = a.name;
        }
        if (b.albumIds.isEmpty && mounted) {
          b.enabled = true;
          await b.changed();
          await _pickAlbums();
          return;
        }
      }
    }
    b.enabled = on;
    await b.changed();
    if (on) b.scan(force: true);
  }

  Future<void> _pickAlbums() async {
    final albums = await b.listAlbums();
    if (!mounted) return;
    final chosen = {...b.albumIds};
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Which albums to back up?'),
          content: SizedBox(
            width: 360,
            child: albums.isEmpty
                ? const Text('No pictures were found on this phone.')
                : ListView(shrinkWrap: true, children: [
                    for (final a in albums)
                      CheckboxListTile(
                        value: chosen.contains(a.id),
                        title: Text(a.name),
                        subtitle: Text('${a.count} items'),
                        onChanged: (v) => setLocal(() {
                          v == true ? chosen.add(a.id) : chosen.remove(a.id);
                        }),
                      ),
                  ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    b.albumIds
      ..clear()
      ..addAll(chosen);
    b.albumNames
      ..clear()
      ..addEntries([for (final a in albums) if (chosen.contains(a.id)) MapEntry(a.id, a.name)]);
    await b.changed();
    if (b.enabled) b.scan(force: true);
  }

  Future<void> _freeUp() async {
    setState(() {
      _planning = true;
      _progress = 'Checking…';
    });
    FreeUpPlan plan;
    try {
      plan = await b.planFreeUp(progress: (t) {
        if (mounted) setState(() => _progress = t);
      });
    } catch (e) {
      if (mounted) {
        setState(() => _planning = false);
        toast(context, 'Could not check: $e');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _planning = false);
    final skipped = plan.skipped.entries.map((e) => '${e.value} × ${freeUpReason(e.key)}').toList();
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(plan.ok.isEmpty ? 'Nothing to free up yet' : 'Free up ${_size(plan.bytes)}?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (plan.ok.isNotEmpty)
            Text('${plan.ok.length} pictures and videos are confirmed safe in your '
                'drive right now, in every account. Removing them from the phone '
                'cannot be undone from here. Android will ask you to confirm.'),
          if (plan.ok.isEmpty)
            const Text('No picture passed every safety check.'),
          if (skipped.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text('Kept on the phone:', style: TextStyle(fontWeight: FontWeight.w600)),
            for (final s in skipped) Text('• $s'),
          ],
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          if (plan.ok.isNotEmpty)
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove from phone')),
        ],
      ),
    );
    if (go != true) return;
    final n = await b.freeUp(plan);
    if (mounted) toast(context, n == 0 ? 'Nothing was removed.' : '$n removed from the phone.');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: b,
      builder: (context, _) {
        final names = [for (final id in b.albumIds) b.albumNames[id] ?? 'Album'];
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SectionHeader('Phone backup'),
          const SizedBox(height: 4),
          Text(
            'Keeps this phone\'s pictures and videos backed up in the background. '
            'Your own upload rules (Wi-Fi, charging, hours, daily limit) apply.',
            style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75), height: 1.4),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            secondary: const Icon(Icons.phone_android),
            title: const Text('Back up this phone'),
            subtitle: Text(b.enabled
                ? (b.status.isEmpty ? 'Looking for new pictures…' : b.status)
                : 'Off'),
            value: b.enabled,
            onChanged: _toggle,
          ),
          if (b.enabled || b.albumIds.isNotEmpty) ...[
            ActionTile(
              icon: Icons.photo_album_outlined,
              title: 'Albums to back up',
              subtitle: names.isEmpty ? 'None chosen' : names.join(', '),
              onTap: _pickAlbums,
            ),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              secondary: const Icon(Icons.videocam_outlined),
              title: const Text('Include videos'),
              value: b.includeVideos,
              onChanged: (v) {
                b.includeVideos = v;
                b.changed();
              },
            ),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              secondary: const Icon(Icons.calendar_month_outlined),
              title: const Text('File by year and month'),
              subtitle: const Text('For example Phone backup / Camera / 2026 / 03 March.'),
              value: b.byMonth,
              onChanged: (v) {
                b.byMonth = v;
                b.changed();
              },
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                FilledButton.tonalIcon(
                  onPressed: b.scanning ? null : () => b.scan(force: true),
                  icon: b.scanning
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.sync),
                  label: Text(b.scanning ? 'Looking…' : 'Back up now'),
                ),
                Text('${b.backedUp} backed up · ${b.waiting} waiting · ${b.onPhone} on the phone',
                    style: Theme.of(context).textTheme.bodySmall),
              ]),
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('Free up space on this phone'),
              subtitle: Text(_planning
                  ? _progress
                  : 'Removes only pictures that Telegram confirms are safe in '
                      'every account, and never the last ${b.keepDays == 0 ? 'few minutes' : '${b.keepDays} days'}.'),
              trailing: DropdownButton<int>(
                value: const [0, 30, 90, 365].contains(b.keepDays) ? b.keepDays : 30,
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Keep none')),
                  DropdownMenuItem(value: 30, child: Text('Keep 30 days')),
                  DropdownMenuItem(value: 90, child: Text('Keep 90 days')),
                  DropdownMenuItem(value: 365, child: Text('Keep a year')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  b.keepDays = v;
                  b.changed();
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _planning ? null : _freeUp,
                  icon: _planning
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.verified_outlined),
                  label: Text(_planning ? 'Checking…' : 'Check what can go'),
                ),
              ),
            ),
          ],
        ]);
      },
    );
  }
}
