import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import '../drive/duplicates.dart';
import 'media_actions.dart';

String _size(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// Finds files that are exact copies of each other, and tidies them up.
/// The extras go to the Trash (you can put them back for 30 days), and the
/// copy that stays gets any star or album the others had.
class DuplicatesPage extends StatefulWidget {
  const DuplicatesPage({super.key, required this.drive});
  final DriveController drive;

  @override
  State<DuplicatesPage> createState() => _DuplicatesPageState();
}

class _DuplicatesPageState extends State<DuplicatesPage> {
  DriveController get d => widget.drive;
  List<DupGroup> _groups = [];
  final _skipped = <String>{};
  final _keepers = <String, String>{};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  void _look() {
    final found = findDuplicates(d.liveEntries);
    for (final g in found) {
      final chosen = _keepers[g.sha256];
      if (chosen != null) {
        final match = g.items.where((e) => e.id == chosen);
        if (match.isNotEmpty) g.keeper = match.first;
      }
    }
    setState(() => _groups = found);
  }

  List<DupGroup> get _active =>
      [for (final g in _groups) if (!_skipped.contains(g.sha256)) g];

  Future<void> _clean(List<DupGroup> groups) async {
    if (groups.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      // The kept copy first takes on every star and album, so nothing is lost.
      for (final g in groups) {
        final m = mergedMeta(g);
        await d.applyImportedMeta(g.keeper.id, favorite: m.favorite, albums: m.albums);
      }
      final ids = {for (final g in groups) for (final e in g.extras) e.id};
      if (!mounted) return;
      final moved = await trashWithConfirm(context, d, ids);
      if (moved && mounted) toast(context, '${ids.length} extra copies moved to the Trash.');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _look();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = _active;
    final extras = active.fold<int>(0, (a, g) => a + g.extras.length);
    final bytes = active.fold<int>(0, (a, g) => a + g.extraBytes);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Find duplicates'),
        actions: [
          IconButton(tooltip: 'Look again', icon: const Icon(Icons.refresh), onPressed: _look),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 96), children: [
            Text(
              'Looks for files with exactly the same contents, even under '
              'different names or in different folders. Telegram has no '
              'storage limit, so this is for tidiness. Extras go to the '
              'Trash, where you can put them back for 30 days.',
              style: TextStyle(height: 1.4, color: scheme.onSurface.withValues(alpha: 0.75)),
            ),
            const SizedBox(height: 16),
            if (_groups.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: Text('No duplicates found. Everything is stored once.')),
              )
            else ...[
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${active.length} sets of copies',
                          style: Theme.of(context).textTheme.titleMedium),
                      Text('$extras extra copies, ${_size(bytes)}'),
                    ]),
                  ),
                  FilledButton.icon(
                    onPressed: _busy || active.isEmpty ? null : () => _clean(active),
                    icon: _busy
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.cleaning_services_outlined),
                    label: const Text('Clean up all'),
                  ),
                ]),
              ),
              const SizedBox(height: 12),
              for (final g in _groups) _group(g),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _group(DupGroup g) {
    final skipped = _skipped.contains(g.sha256);
    return Opacity(
      opacity: skipped ? 0.5 : 1,
      child: Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${g.items.length} copies of one file · ${_size(g.items.first.size)} each',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            for (final e in g.items) _row(g, e),
            const SizedBox(height: 4),
            Row(children: [
              TextButton(
                onPressed: () => setState(() {
                  skipped ? _skipped.remove(g.sha256) : _skipped.add(g.sha256);
                }),
                child: Text(skipped ? 'Include again' : 'Skip this one'),
              ),
              const Spacer(),
              FilledButton.tonal(
                onPressed: _busy || skipped ? null : () => _clean([g]),
                child: Text('Trash ${g.extras.length} extra'),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _row(DupGroup g, DriveEntry e) {
    final scheme = Theme.of(context).colorScheme;
    final keep = g.keeper.id == e.id;
    final thumb = d.thumbOf(e);
    final tags = [
      if (e.favorite) 'starred',
      if (e.albums.isNotEmpty) 'in ${e.albums.length} album${e.albums.length == 1 ? '' : 's'}',
      if (e.encrypted) 'encrypted',
      if (e.mirrorMsgIds.length >= e.parts) 'in both accounts',
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      selected: keep,
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 48,
          height: 48,
          child: thumb != null
              ? Image.memory(thumb, fit: BoxFit.cover, cacheWidth: 120)
              : ColoredBox(
                  color: scheme.surfaceContainerHighest,
                  child: Icon(Icons.insert_drive_file_outlined, color: scheme.outline),
                ),
        ),
      ),
      title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${e.folder.isEmpty ? 'Top level' : e.folder}'
        '${tags.isEmpty ? '' : '\n${tags.join(' · ')}'}',
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      ),
      isThreeLine: tags.isNotEmpty,
      trailing: keep
          ? const Chip(label: Text('Keep'), visualDensity: VisualDensity.compact)
          : TextButton(
              onPressed: () => setState(() {
                g.keeper = e;
                _keepers[g.sha256] = e.id;
              }),
              child: const Text('Keep this'),
            ),
    );
  }
}
