import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../export/export_job.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// Save a full copy of the drive on a disk of your own.
class ExportPage extends StatefulWidget {
  const ExportPage({super.key, required this.drive, required this.job});
  final DriveController drive;
  final ExportJob job;

  @override
  State<ExportPage> createState() => _ExportPageState();
}

class _ExportPageState extends State<ExportPage> {
  ExportJob get job => widget.job;
  String _folder = '';

  @override
  void initState() {
    super.initState();
    if (!job.busy && job.stage != ExportStage.paused) job.prepare(folder: _folder);
  }

  Future<void> _choose() async {
    final dir = await FilePicker.getDirectoryPath();
    if (dir == null) return;
    await job.chooseDestination(dir);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Offline copy')),
      body: ListenableBuilder(
        listenable: job,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 80), children: [
              Text(
                'Save a full copy of your files on a disk of your own, so a '
                'copy exists even outside Telegram. Files keep their folders '
                'and dates. Run it again any time: only new files are added.',
                style: TextStyle(height: 1.4, color: scheme.onSurface.withValues(alpha: 0.75)),
              ),
              const SizedBox(height: 16),
              _scope(),
              const SizedBox(height: 12),
              _destination(scheme),
              if (job.encryptedCount > 0) ...[
                const SizedBox(height: 12),
                _warning(scheme),
              ],
              const SizedBox(height: 16),
              _controls(),
              if (job.stage != ExportStage.idle && job.stage != ExportStage.ready) ...[
                const SizedBox(height: 16),
                _progress(),
              ],
            ]),
          ),
        ),
      ),
    );
  }

  Widget _scope() {
    final folders = ['', ...widget.drive.allFolders.toList()..sort()];
    return Row(children: [
      const Text('What to save:  '),
      Expanded(
        child: DropdownButton<String>(
          isExpanded: true,
          value: folders.contains(_folder) ? _folder : '',
          items: [
            for (final f in folders)
              DropdownMenuItem(value: f, child: Text(f.isEmpty ? 'Everything' : f, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: job.busy
              ? null
              : (v) {
                  setState(() => _folder = v ?? '');
                  job.prepare(folder: _folder);
                },
        ),
      ),
    ]);
  }

  Widget _destination(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${job.total} files, ${_size(job.totalBytes)}',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: Text(job.dest.isEmpty ? 'No place chosen yet' : job.dest,
                maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          OutlinedButton.icon(
            onPressed: job.busy ? null : _choose,
            icon: const Icon(Icons.folder_open),
            label: Text(job.dest.isEmpty ? 'Choose where' : 'Change'),
          ),
        ]),
        if (job.freeBytes != null) ...[
          const SizedBox(height: 6),
          Text(
            'Free on that disk: ${_size(job.freeBytes!)}'
            '${job.notEnoughRoom ? '. This is not enough for everything.' : ''}',
            style: TextStyle(color: job.notEnoughRoom ? scheme.error : null),
          ),
        ],
      ]),
    );
  }

  Widget _warning(ColorScheme scheme) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.lock_open_outlined),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '${job.encryptedCount} of these files are encrypted in your drive. '
              'The copy is saved readable, so anyone with that disk can open '
              'them. Use a disk that is itself protected (BitLocker or FileVault).'
              '${job.locked ? ' Encryption is locked right now, so those files will be skipped until you unlock it.' : ''}',
              style: const TextStyle(height: 1.4),
            ),
          ),
        ]),
      );

  Widget _controls() {
    final ready = job.dest.isNotEmpty && job.total > 0;
    return Wrap(spacing: 12, runSpacing: 8, children: [
      if (job.busy)
        FilledButton.tonalIcon(onPressed: job.pause, icon: const Icon(Icons.pause), label: const Text('Pause'))
      else
        FilledButton.icon(
          onPressed: ready ? job.start : null,
          icon: const Icon(Icons.save_alt),
          label: Text(job.stage == ExportStage.paused
              ? 'Continue'
              : job.stage == ExportStage.finished
                  ? 'Update the copy'
                  : 'Start saving'),
        ),
      if (job.dest.isNotEmpty && !job.busy && Platform.isWindows)
        OutlinedButton.icon(
          onPressed: () => Process.start('explorer', [job.dest.replaceAll('/', '\\')]),
          icon: const Icon(Icons.folder_open),
          label: const Text('Open the folder'),
        ),
    ]);
  }

  Widget _progress() {
    final seen = job.saved + job.alreadyThere;
    final share = job.total == 0 ? 0.0 : (seen / job.total).clamp(0.0, 1.0);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: LinearProgressIndicator(value: share, minHeight: 10),
      ),
      const SizedBox(height: 8),
      Text('$seen of ${job.total} files · ${_size(job.bytesDone)} of ${_size(job.totalBytes)}'
          '${job.alreadyThere > 0 ? ' · ${job.alreadyThere} were already there' : ''}'),
      if (job.busy && job.current.isNotEmpty)
        Text(job.current, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall),
      if (job.message.isNotEmpty) ...[
        const SizedBox(height: 6),
        Text(job.message),
      ],
      if (job.failures.isNotEmpty) ...[
        const SizedBox(height: 8),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text('${job.failures.length} could not be saved'),
          children: [for (final f in job.failures.take(50)) ListTile(dense: true, title: Text(f))],
        ),
      ],
    ]);
  }
}
