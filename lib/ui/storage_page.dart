import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../drive/storage_overview.dart';
import 'duplicates_page.dart';
import 'sections.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

const _kindNames = {
  'photos': ('Photos', Icons.image_outlined),
  'videos': ('Videos', Icons.videocam_outlined),
  'docs': ('Documents', Icons.description_outlined),
  'other': ('Other files', Icons.insert_drive_file_outlined),
};

/// What is in the drive and how well it is protected.
class StoragePage extends StatelessWidget {
  const StoragePage({super.key, required this.drive});
  final DriveController drive;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Storage overview')),
      body: ListenableBuilder(
        listenable: drive,
        builder: (context, _) {
          final o = buildOverview(
            drive.state.entries,
            kindOf: categoryOf,
            mirrorExpected: drive.mirrorReady,
          );
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 96), children: [
                _summary(context, o),
                const SectionHeader('What it is'),
                const SizedBox(height: 8),
                ..._kinds(context, o),
                const SectionHeader('By year'),
                const SizedBox(height: 8),
                ..._years(context, o),
                const SectionHeader('The biggest files'),
                for (final e in o.largest)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: const Icon(Icons.insert_drive_file_outlined),
                    title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(e.folder.isEmpty ? 'Top level' : e.folder,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: Text(_size(e.size)),
                  ),
                const SectionHeader('How safe it is'),
                const SizedBox(height: 4),
                ..._protection(context, o),
                const SectionHeader('On this device'),
                ..._offline(context),
                const SectionHeader('Local cache'),
                _CacheSection(drive: drive),
                const SectionHeader('Could be tidied'),
                ..._tidy(context, o),
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _summary(BuildContext context, StorageOverview o) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_size(o.bytes), style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 4),
        Text('${o.files} files in your drive'
            '${o.unfinished > 0 ? ' · ${o.unfinished} still uploading' : ''}'),
        const SizedBox(height: 4),
        Text('Telegram sets no limit on how much you can store.',
            style: Theme.of(context).textTheme.bodySmall),
      ]),
    );
  }

  List<Widget> _kinds(BuildContext context, StorageOverview o) {
    final order = ['photos', 'videos', 'docs', 'other'];
    return [
      for (final k in order)
        if (o.byKind[k] != null)
          _bar(context, _kindNames[k]!.$1, '${o.byKind[k]!.files} files', o.byKind[k]!.bytes,
              o.bytes, icon: _kindNames[k]!.$2),
    ];
  }

  List<Widget> _years(BuildContext context, StorageOverview o) {
    final top = o.byYear.take(15).toList();
    final max = top.fold<int>(0, (a, y) => y.bytes > a ? y.bytes : a);
    return [
      for (final y in top)
        _bar(context, y.year == 0 ? 'Undated' : '${y.year}', '${y.files} files', y.bytes, max),
    ];
  }

  Widget _bar(BuildContext context, String label, String sub, int bytes, int total,
      {IconData? icon}) {
    final share = total == 0 ? 0.0 : (bytes / total).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (icon != null) ...[Icon(icon, size: 18), const SizedBox(width: 8)],
          Expanded(child: Text(label)),
          Text('${_size(bytes)} · $sub', style: Theme.of(context).textTheme.bodySmall),
        ]),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: share, minHeight: 8),
        ),
      ]),
    );
  }

  List<Widget> _protection(BuildContext context, StorageOverview o) {
    final scheme = Theme.of(context).colorScheme;
    final mirror = drive.mirrorReady;
    return [
      if (!mirror)
        const ActionTile(
          icon: Icons.shield_outlined,
          title: 'No mirror account yet',
          subtitle: 'Everything is in one account. Add a second account for a second copy.',
        )
      else if (o.notInMirror == 0)
        ActionTile(
          icon: Icons.verified_outlined,
          title: 'Every file is in both accounts',
          subtitle: '${o.files} files, ${_size(o.bytes)}',
          trailing: Icon(Icons.check_circle, color: scheme.primary),
        )
      else
        ActionTile(
          icon: Icons.warning_amber_outlined,
          title: '${o.notInMirror} files are not in the mirror yet',
          subtitle: '${_size(o.notInMirrorBytes)} has only one copy. Copy it now.',
          trailing: FilledButton(onPressed: drive.syncMirror, child: const Text('Copy now')),
        ),
      ActionTile(
        icon: Icons.lock_outline,
        title: '${o.encryptedFiles} encrypted, ${o.plainFiles} not encrypted',
        subtitle: o.plainFiles == 0
            ? 'Everything is protected by your passphrase.'
            : 'Unencrypted files are readable by anyone with access to the Telegram accounts.',
      ),
    ];
  }

  List<Widget> _offline(BuildContext context) {
    final folders = drive.offlineFolders.toList()..sort();
    return [
      ActionTile(
        icon: Icons.download_for_offline_outlined,
        title: drive.offlineCount == 0
            ? 'Nothing is kept on this device'
            : '${drive.offlineCount} files kept (${_size(drive.offlineBytes)})',
        subtitle: drive.offlineBusy
            ? drive.offlineStatus
            : 'Files you keep here open without the internet. Choose them with '
                '"Keep on this device" on a file or folder.',
        trailing: drive.offlineCount == 0 && folders.isEmpty
            ? null
            : TextButton(
                onPressed: () async => drive.clearOffline(),
                child: const Text('Remove all'),
              ),
      ),
      for (final f in folders)
        ActionTile(
          icon: Icons.folder_outlined,
          title: f,
          subtitle: 'Kept with everything inside, including new files.',
          trailing: TextButton(
            onPressed: () => drive.removeFolderOffline(f),
            child: const Text('Stop'),
          ),
        ),
    ];
  }

  List<Widget> _tidy(BuildContext context, StorageOverview o) {
    return [
      ActionTile(
        icon: Icons.content_copy_outlined,
        title: o.duplicateFiles == 0
            ? 'No duplicate files'
            : '${o.duplicateFiles} extra copies (${_size(o.duplicateBytes)})',
        subtitle: o.duplicateFiles == 0 ? 'Everything is stored once.' : 'Identical files stored more than once.',
        onTap: o.duplicateFiles == 0
            ? null
            : () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => DuplicatesPage(drive: drive)),
                ),
      ),
      ActionTile(
        icon: Icons.delete_outline,
        title: 'Trash: ${o.trashFiles} files (${_size(o.trashBytes)})',
        subtitle: 'Removed for good after 30 days.',
      ),
      ActionTile(
        icon: Icons.history,
        title: 'Earlier versions: ${o.versionFiles} files (${_size(o.versionBytes)})',
        subtitle: 'Kept so you can go back to an older copy of a file.',
      ),
    ];
  }
}

/// Previews, thumbnails and downloaded Telegram files sitting on this
/// device right now, with a button to clear them, like a browser cache.
class _CacheSection extends StatefulWidget {
  const _CacheSection({required this.drive});
  final DriveController drive;

  @override
  State<_CacheSection> createState() => _CacheSectionState();
}

class _CacheSectionState extends State<_CacheSection> {
  int? _bytes;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final bytes = await widget.drive.cacheBytes();
    if (mounted) setState(() => _bytes = bytes);
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear cache?'),
        content: const Text(
          'Removes previews, thumbnails and downloaded copies kept on this '
          'device to speed up browsing and playback. Nothing is deleted from '
          'Telegram, and files you chose to "Keep on this device" are not '
          'touched. Everything else is fetched again next time you need it.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Clear cache')),
        ],
      ),
    );
    if (ok != true) return;
    await widget.drive.clearCache();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    final clearing = widget.drive.clearingCache;
    return ActionTile(
      icon: Icons.cleaning_services_outlined,
      title: bytes == null ? 'Checking local cache…' : '${_size(bytes)} used on this device',
      subtitle: 'Previews, thumbnails and downloaded copies. Safe to clear; '
          '"Keep on this device" files are not touched.',
      trailing: clearing
          ? const SizedBox(
              width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : TextButton(
              onPressed: (bytes ?? 0) == 0 ? null : _clear,
              child: const Text('Clear cache'),
            ),
    );
  }
}
