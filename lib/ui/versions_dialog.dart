import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

String _when(String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return iso;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)}  ${two(t.hour)}:${two(t.minute)}';
}

/// Lists every stored version of a file: restore one, save a copy, or delete
/// an old one for good.
Future<void> showVersions(
  BuildContext context,
  DriveController drive,
  DriveEntry entry, {
  required void Function(DriveEntry) onSave,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => _VersionsDialog(drive: drive, entry: entry, onSave: onSave),
  );
}

class _VersionsDialog extends StatelessWidget {
  const _VersionsDialog({required this.drive, required this.entry, required this.onSave});
  final DriveController drive;
  final DriveEntry entry;
  final void Function(DriveEntry) onSave;

  Future<void> _restore(BuildContext context, DriveEntry v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Make this the current version?'),
        content: Text(
            'The file becomes the one from ${_when(v.uploadedAt)}. The version '
            'you have now is kept as an earlier version, so nothing is lost.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        await drive.restoreVersion(v.id);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(SnackBar(content: Text('$e')));
        }
      }
    }
  }

  Future<void> _delete(BuildContext context, DriveEntry v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this version for good?'),
        content: Text(
            'The version from ${_when(v.uploadedAt)} is removed from the vault '
            'and the mirror. This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete version'),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        await drive.deleteVersion(v.id);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(SnackBar(content: Text('$e')));
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: drive,
      builder: (context, _) {
        final versions = drive.versionsOfEntry(entry);
        return AlertDialog(
          title: Text(versions.isEmpty ? 'Versions' : versions.first.name,
              overflow: TextOverflow.ellipsis),
          content: SizedBox(
            width: 460,
            child: versions.isEmpty
                ? const Text('This file has no stored versions.')
                : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      'GramDrive keeps the last ${drive.maxVersions} earlier '
                      'versions of a file when it is replaced.',
                      style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.7)),
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: ListView(shrinkWrap: true, children: [
                        for (final (i, v) in versions.indexed)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              i == 0 ? Icons.check_circle : Icons.history,
                              color: i == 0 ? scheme.primary : null,
                            ),
                            title: Text(i == 0 ? 'Current version' : _when(v.uploadedAt)),
                            subtitle: Text([
                              if (i == 0) _when(v.uploadedAt),
                              _size(v.size),
                              if (v.encrypted) 'encrypted',
                            ].join('  ·  ')),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              if (i > 0)
                                TextButton(
                                  onPressed: () => _restore(context, v),
                                  child: const Text('Restore'),
                                ),
                              IconButton(
                                tooltip: 'Save a copy',
                                icon: const Icon(Icons.download_outlined),
                                onPressed: () => onSave(v),
                              ),
                              if (i > 0)
                                IconButton(
                                  tooltip: 'Delete this version',
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () => _delete(context, v),
                                ),
                            ]),
                          ),
                      ]),
                    ),
                  ]),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }
}
