import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../drive/drive_controller.dart';
import '../import/importer.dart';
import '../import/rclone_tool.dart';
import 'media_actions.dart';
import 'sections.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// Bring in a Google Photos export, or any folder (such as OneDrive).
class ImportPage extends StatefulWidget {
  const ImportPage({super.key, required this.drive, required this.job});
  final DriveController drive;
  final ImportJob job;

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> {
  ImportJob get job => widget.job;
  final _root = TextEditingController(text: 'Google Photos');
  bool _unfinished = false;

  // OneDrive.
  bool _cloudChecked = false;
  bool _cloudHasTool = false;
  bool _cloudSignedIn = false;
  bool _cloudBusy = false;
  String _cloudNote = '';
  List<String> _cloudFolders = [];
  final _cloudChosen = <String>{};
  bool _cloudAdvanced = false;
  final _clientId = TextEditingController();
  final _clientSecret = TextEditingController();

  @override
  void initState() {
    super.initState();
    _checkCloud();
    job.hasUnfinished().then((v) {
      if (mounted && job.stage == ImportStage.idle) setState(() => _unfinished = v);
    });
  }

  Future<void> _checkCloud() async {
    final tool = await job.cloudTool();
    final has = await tool.find() != null;
    if (!mounted) return;
    setState(() {
      _cloudChecked = true;
      _cloudHasTool = has;
      _cloudSignedIn = tool.signedIn;
    });
    if (tool.signedIn && _cloudFolders.isEmpty) await _loadFolders();
  }

  Future<void> _connectCloud() async {
    final tool = await job.cloudTool();
    setState(() {
      _cloudBusy = true;
      _cloudNote = '';
    });
    try {
      if (await tool.find() == null) {
        setState(() => _cloudNote = 'Installing rclone… Windows may ask permission.');
        final msg = await tool.install();
        if (await tool.find() == null) throw RcloneException(msg);
      }
      setState(() => _cloudNote =
          'Your browser opens so you can sign in to Microsoft. Come back here afterwards.');
      await tool.signInOneDrive(
        clientId: _clientId.text.trim(),
        clientSecret: _clientSecret.text.trim(),
      );
      _cloudSignedIn = true;
      _cloudHasTool = true;
      _cloudNote = '';
      await _loadFolders();
    } on RcloneException catch (e) {
      _cloudNote = e.message;
    } catch (e) {
      _cloudNote = '$e';
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  Future<void> _loadFolders() async {
    final tool = await job.cloudTool();
    setState(() {
      _cloudBusy = true;
      _cloudNote = 'Looking at your OneDrive…';
    });
    try {
      final folders = await tool.topFolders();
      _cloudFolders = folders;
      _cloudChosen
        ..clear()
        ..addAll(['', ...folders]);
      _cloudNote = '';
    } on RcloneException catch (e) {
      _cloudNote = e.message;
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  Future<void> _disconnectCloud() async {
    final tool = await job.cloudTool();
    await tool.signOut();
    setState(() {
      _cloudSignedIn = false;
      _cloudFolders = [];
      _cloudChosen.clear();
      _cloudNote = 'Disconnected. GramDrive no longer has access to your OneDrive.';
    });
  }

  Future<void> _scanCloud() async {
    final tool = await job.cloudTool();
    _root.text = 'OneDrive';
    job.root = 'OneDrive';
    job.cloud = tool;
    // Keep the order stable: top-level files first.
    final chosen = ['', ..._cloudFolders].where(_cloudChosen.contains).toList();
    await job.scan(kind: ImportKind.cloud, paths: chosen, keepDone: false);
  }

  @override
  void dispose() {
    _clientId.dispose();
    _clientSecret.dispose();
    _root.dispose();
    super.dispose();
  }

  Future<void> _pickZips() async {
    final r = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final paths = [for (final f in r) if (f.path != null) f.path!];
    if (paths.isEmpty) return;
    job.root = _rootName('Google Photos');
    await job.scan(kind: ImportKind.takeout, paths: paths);
  }

  Future<void> _pickTakeoutFolder() async {
    final dir = await FilePicker.getDirectoryPath();
    if (dir == null) return;
    job.root = _rootName('Google Photos');
    await job.scan(kind: ImportKind.takeout, paths: [dir]);
  }

  Future<void> _pickFolder() async {
    final dir = await FilePicker.getDirectoryPath();
    if (dir == null) return;
    final label = p.basename(dir).isEmpty ? 'Imported' : p.basename(dir);
    _root.text = label;
    job.root = label;
    await job.scan(kind: ImportKind.folder, paths: [dir]);
  }

  String _rootName(String fallback) {
    final t = _root.text.trim();
    return t.isEmpty ? fallback : t.replaceAll(RegExp(r'[\\/]'), '_');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Import')),
      body: ListenableBuilder(
        listenable: job,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 80), children: [
              Text(
                'Bring in your photos and files from somewhere else. They are '
                'uploaded slowly and carefully, using your own upload rules '
                'and daily limit, so it can take days for a big library. '
                'You can stop at any time and carry on later.',
                style: TextStyle(
                  height: 1.4,
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.75),
                ),
              ),
              const SizedBox(height: 16),
              if (_unfinished && job.stage == ImportStage.idle) _resumeBanner(),
              switch (job.stage) {
                ImportStage.idle => _chooser(),
                ImportStage.scanning => _scanning(),
                ImportStage.ready => _ready(),
                _ => _progress(),
              },
            ]),
          ),
        ),
      ),
    );
  }

  Widget _resumeBanner() => Card(
        child: ListTile(
          leading: const Icon(Icons.history),
          title: const Text('An earlier import was not finished'),
          subtitle: const Text('Continue it. What is already stored is skipped.'),
          trailing: FilledButton(
            onPressed: () async {
              setState(() => _unfinished = false);
              await job.resumeSaved();
              if (job.stage == ImportStage.ready) await job.start();
            },
            child: const Text('Continue'),
          ),
        ),
      );

  Widget _chooser() {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (job.message.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(job.message, style: TextStyle(color: scheme.error)),
        ),
      const SectionHeader('Google Photos'),
      const SizedBox(height: 8),
      Text(
        '1. Go to takeout.google.com and export only Google Photos.\n'
        '2. Download the ZIP files when Google says they are ready.\n'
        '3. Choose them here. Real dates, stars and albums are kept.',
        style: TextStyle(height: 1.5, color: scheme.onSurface.withValues(alpha: 0.8)),
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 12, runSpacing: 12, children: [
        FilledButton.icon(
          onPressed: _pickZips,
          icon: const Icon(Icons.folder_zip_outlined),
          label: const Text('Choose the ZIP files'),
        ),
        OutlinedButton.icon(
          onPressed: _pickTakeoutFolder,
          icon: const Icon(Icons.folder_open),
          label: const Text('Or a folder you unpacked'),
        ),
      ]),
      if (RcloneTool.supported) ..._oneDriveSection(scheme),
      const SectionHeader('An old disk, or any folder'),
      const SizedBox(height: 8),
      Text(
        'Choose the folder. Folders and file dates are kept. If it is the '
        'OneDrive folder on this computer, files that are only online are '
        'downloaded by OneDrive as they are read, so the first pass can be slow.',
        style: TextStyle(height: 1.5, color: scheme.onSurface.withValues(alpha: 0.8)),
      ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: _pickFolder,
        icon: const Icon(Icons.folder_open),
        label: const Text('Choose a folder'),
      ),
    ]);
  }

  List<Widget> _oneDriveSection(ColorScheme scheme) {
    return [
      const SectionHeader('OneDrive'),
      const SizedBox(height: 8),
      Text(
        'Sign in to your Microsoft account and GramDrive copies your OneDrive '
        'files straight to your drive, a few at a time, with no need to '
        'download everything first. It uses rclone, a well-known open-source '
        'program. The sign-in is kept only while the import runs.',
        style: TextStyle(height: 1.5, color: scheme.onSurface.withValues(alpha: 0.8)),
      ),
      const SizedBox(height: 12),
      if (!_cloudChecked)
        const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator())
      else if (!_cloudSignedIn) ...[
        Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilledButton.icon(
            onPressed: _cloudBusy ? null : _connectCloud,
            icon: _cloudBusy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.cloud_outlined),
            label: Text(_cloudHasTool ? 'Sign in to OneDrive' : 'Install rclone and sign in'),
          ),
          TextButton(
            onPressed: () => setState(() => _cloudAdvanced = !_cloudAdvanced),
            child: Text(_cloudAdvanced ? 'Hide advanced' : 'Advanced'),
          ),
        ]),
        if (_cloudAdvanced) ...[
          const SizedBox(height: 8),
          Text(
            'Optional: use your own Microsoft app (from the Azure portal). '
            'OneDrive slows down shared apps more, which matters for a big library.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _clientId,
            decoration: const InputDecoration(labelText: 'Application (client) ID'),
          ),
          TextField(
            controller: _clientSecret,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Client secret (if it has one)'),
          ),
        ],
      ] else ...[
        Row(children: [
          const Icon(Icons.check_circle, color: Color(0xFF34A853)),
          const SizedBox(width: 8),
          const Expanded(child: Text('Signed in to OneDrive')),
          TextButton(onPressed: _cloudBusy ? null : _disconnectCloud, child: const Text('Disconnect')),
        ]),
        if (_cloudFolders.isNotEmpty || _cloudChosen.contains('')) ...[
          const SizedBox(height: 8),
          Row(children: [
            const Expanded(child: Text('What to bring in:')),
            TextButton(
              onPressed: () => setState(() => _cloudChosen
                ..clear()
                ..addAll(['', ..._cloudFolders])),
              child: const Text('Select all'),
            ),
            TextButton(
              onPressed: _cloudChosen.isEmpty ? null : () => setState(_cloudChosen.clear),
              child: const Text('Deselect all'),
            ),
          ]),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Files at the top level'),
            value: _cloudChosen.contains(''),
            onChanged: (v) => setState(() => v == true ? _cloudChosen.add('') : _cloudChosen.remove('')),
          ),
          for (final f in _cloudFolders)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.folder_outlined),
              title: Text(f),
              value: _cloudChosen.contains(f),
              onChanged: (v) => setState(() => v == true ? _cloudChosen.add(f) : _cloudChosen.remove(f)),
            ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _cloudBusy || _cloudChosen.isEmpty ? null : _scanCloud,
            icon: const Icon(Icons.search),
            label: const Text('Look at what will be imported'),
          ),
        ],
      ],
      if (_cloudNote.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_cloudNote,
              style: TextStyle(color: _cloudBusy ? null : scheme.error)),
        ),
    ];
  }

  Widget _scanning() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Row(children: [
          const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3)),
          const SizedBox(width: 16),
          Expanded(child: Text(job.message)),
        ]),
      );

  Widget _ready() {
    final plan = job.plan!;
    final takeout = job.kind == ImportKind.takeout;
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (job.message.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(job.message),
        ),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${plan.files.length} files, ${_size(plan.bytes)}',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          if (job.stored > 0) Text('${job.stored} are already stored and will be skipped.'),
          if (takeout) ...[
            Text('${plan.albums.length} albums, ${plan.favorites} starred'),
            if (plan.duplicates > 0)
              Text('${plan.duplicates} copies of the same picture are stored only once.'),
            if (plan.withoutDate > 0)
              Text('${plan.withoutDate} had no date information; their file date is used.'),
          ],
        ]),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: _root,
        decoration: const InputDecoration(
          labelText: 'Put them in this folder of your drive',
        ),
        onChanged: (v) => job.root = _rootName('Imported'),
      ),
      if (takeout) ...[
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('File by year and month'),
          value: job.byMonth,
          onChanged: (v) {
            job.byMonth = v;
            job.scan(kind: job.kind, paths: job.inputs, keepDone: true);
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Keep my albums'),
          value: job.keepAlbums,
          onChanged: (v) {
            job.keepAlbums = v;
            job.scan(kind: job.kind, paths: job.inputs, keepDone: true);
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Keep my stars'),
          value: job.keepStars,
          onChanged: (v) => setState(() => job.keepStars = v),
        ),
      ],
      const SizedBox(height: 12),
      Wrap(spacing: 12, children: [
        FilledButton.icon(
          onPressed: () {
            job.root = _rootName(takeout ? 'Google Photos' : 'Imported');
            // The folder name decides where files go: look again with it.
            job.scan(kind: job.kind, paths: job.inputs, keepDone: true).then((_) {
              if (job.stage == ImportStage.ready) job.start();
            });
          },
          icon: const Icon(Icons.cloud_upload_outlined),
          label: const Text('Start importing'),
        ),
        TextButton(onPressed: job.cancel, child: const Text('Cancel')),
      ]),
    ]);
  }

  Widget _progress() {
    final total = job.total;
    final share = total == 0 ? 0.0 : (job.stored / total).clamp(0.0, 1.0);
    final running = job.stage == ImportStage.running;
    final finished = job.stage == ImportStage.finished;
    final failed = job.failedInQueue + job.failed;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        finished
            ? 'Import finished'
            : running
                ? 'Importing…'
                : 'Paused',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 12),
      ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: LinearProgressIndicator(value: share, minHeight: 10),
      ),
      const SizedBox(height: 8),
      Text('${job.stored} of $total stored'
          '${failed > 0 ? ' · $failed could not be sent (see Transfers)' : ''}'),
      if (job.message.isNotEmpty) ...[
        const SizedBox(height: 6),
        Text(job.message, style: Theme.of(context).textTheme.bodySmall),
      ],
      if (!finished && widget.drive.holdReason.isNotEmpty) ...[
        const SizedBox(height: 6),
        StatusDot(on: false, label: widget.drive.holdReason),
      ],
      const SizedBox(height: 16),
      Wrap(spacing: 12, children: [
        if (running)
          FilledButton.tonalIcon(
            onPressed: job.pause,
            icon: const Icon(Icons.pause),
            label: const Text('Pause'),
          )
        else if (!finished)
          FilledButton.icon(
            onPressed: job.start,
            icon: const Icon(Icons.play_arrow),
            label: const Text('Continue'),
          ),
        if (finished)
          FilledButton(
            onPressed: () {
              job.reset();
              toast(context, 'Done. Look in the Photos tab.');
            },
            child: const Text('Done'),
          )
        else
          TextButton(onPressed: job.cancel, child: const Text('Cancel import')),
      ]),
    ]);
  }
}
