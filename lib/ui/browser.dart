import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import '../drive/search.dart';
import '../platform/android_folder_import.dart';
import '../telegram/account.dart';
import 'theme.dart';
import '../drive/delete_guard.dart';
import 'album_dialogs.dart';
import 'delete_dialog.dart';
import 'doc_viewer.dart';
import 'transfers.dart';
import 'versions_dialog.dart';
import 'viewer.dart';

enum ViewMode {
  list('List', Icons.view_list),
  compact('Compact', Icons.view_headline),
  details('Details', Icons.table_rows),
  iconsSmall('Small icons', Icons.apps),
  iconsLarge('Large icons', Icons.grid_view),
  thumbnails('Thumbnails', Icons.photo_size_select_large),
  wall('Media wall', Icons.photo_library),
  gallery('Gallery', Icons.view_carousel);

  const ViewMode(this.label, this.icon);
  final String label;
  final IconData icon;
}

enum SortKey { name, date, size, type }

/// Thumbnails are made at 320px on the long side; zooming the media wall
/// much past that just blows the same pixels up bigger, not sharper.
const _maxWallZoom = 260.0;

String formatSize(int bytes) {
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

String _ext(String name) =>
    name.contains('.') ? name.split('.').last.toLowerCase() : '';

String _date(DriveEntry e) =>
    e.uploadedAt.length >= 10 ? e.uploadedAt.substring(0, 10) : '';

IconData iconFor(DriveEntry e) {
  const archives = {'zip', 'rar', '7z', 'tar', 'gz'};
  const audio = {'mp3', 'flac', 'wav', 'm4a', 'aac', 'ogg'};
  final ext = _ext(e.name);
  if (archives.contains(ext)) return Icons.folder_zip;
  if (audio.contains(ext)) return Icons.audiotrack;
  return switch (categoryOf(e.name)) {
    'photos' => Icons.image,
    'videos' => Icons.videocam,
    'docs' => Icons.description,
    _ => Icons.insert_drive_file,
  };
}

/// One row of the media wall: pictures side by side, all the same height.
class _WallRow {
  _WallRow(this.items, this.height, {required this.full});
  final List<DriveEntry> items;
  final double height;

  /// A full row fills the whole width; the last one may not.
  final bool full;
}

/// A tappable tile that works with a mouse, a finger and the keyboard: it
/// can be focused (with a visible ring), opened with Enter or Space, and it
/// reads out its name to a screen reader.
class _Pressable extends StatefulWidget {
  const _Pressable({
    required this.child,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.selected = false,
  });
  final Widget child;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final bool selected;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final ring = Theme.of(context).colorScheme.primary;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.label,
      excludeSemantics: true,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: FocusableActionDetector(
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onSecondaryTap: widget.onSecondaryTap,
          child: Stack(fit: StackFit.expand, children: [
            widget.child,
            if (_focused)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(border: Border.all(color: ring, width: 3)),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _Item {
  _Item.folder(this.folder) : entry = null;
  _Item.file(this.entry) : folder = null;
  final String? folder;
  final DriveEntry? entry;
  bool get isFolder => folder != null;
}

class DriveBrowser extends StatefulWidget {
  const DriveBrowser({super.key, required this.drive, required this.accounts});
  final DriveController drive;
  final List<AccountController> accounts;

  @override
  State<DriveBrowser> createState() => _DriveBrowserState();
}

class _DriveBrowserState extends State<DriveBrowser> {
  String folder = '';
  ViewMode mode = ViewMode.wall;
  SortKey sortKey = SortKey.name;
  bool ascending = true;
  String query = '';
  final filter = SearchFilter();
  final selected = <String>{};
  String? galleryId;
  bool inTrash = false;
  bool selectMode = false;

  // Media wall: the wanted row height is the zoom.
  double wallHeight = 160;
  final _wallScroll = ScrollController();
  final _pointers = <int, Offset>{};
  double _pinchStartDistance = 0;
  double _pinchStartHeight = 160;
  bool _pinching = false;
  Timer? _searchTimer;
  bool _settingsRead = false;
  final _search = TextEditingController();

  DriveController get d => widget.drive;

  /// Words typed, or any filter chosen.
  bool get _searching => query.trim().isNotEmpty || filter.active;

  bool _passes(DriveEntry e) =>
      matchesText(e, query) &&
      matchesFilter(e, filter,
          kindOf: categoryOf, now: DateTime.now(), mirrorExpected: d.mirrorReady);

  @override
  void dispose() {
    _searchTimer?.cancel();
    _wallScroll.dispose();
    _search.dispose();
    super.dispose();
  }

  // ---- helpers -------------------------------------------------------------

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _toast('$e');
    }
  }

  void _readSettings() {
    if (_settingsRead) return;
    _settingsRead = true;
    final ui = d.state.ui;
    mode = ViewMode.values.firstWhere(
      (m) => m.name == ui['viewMode'],
      orElse: () => ViewMode.wall,
    );
    sortKey = SortKey.values.firstWhere(
      (k) => k.name == ui['sortKey'],
      orElse: () => SortKey.name,
    );
    ascending = ui['ascending'] != 'false';
    wallHeight = (double.tryParse(ui['wallHeight'] ?? '') ?? 160).clamp(60.0, _maxWallZoom);
    // Pictures uploaded before previews existed get theirs in the background.
    WidgetsBinding.instance.addPostFrameCallback((_) => d.buildThumbnails());
  }

  List<_Item> _items() {
    final folders = !_searching && !inTrash ? d.subfolders(folder) : <String>[];
    final files = (inTrash
            ? d.trashed
            : !_searching
                ? d.entriesIn(folder)
                : d.liveEntries.where(_passes))
        .toList();
    int cmp(DriveEntry a, DriveEntry b) {
      final r = switch (sortKey) {
        SortKey.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        SortKey.date => a.uploadedAt.compareTo(b.uploadedAt),
        SortKey.size => a.size.compareTo(b.size),
        SortKey.type => _ext(a.name).compareTo(_ext(b.name)),
      };
      return ascending ? r : -r;
    }

    files.sort(cmp);
    return [
      for (final f in folders) _Item.folder(f),
      for (final e in files) _Item.file(e),
    ];
  }

  String _label(String path) => path.split('/').last;

  // ---- actions ---------------------------------------------------------------

  Future<String?> _ask(String title, String label, {String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirm(String title, String text,
      {String action = 'Delete'}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _newFolder() async {
    final name = await _ask('New folder', 'Folder name');
    if (name == null || name.trim().isEmpty) return;
    await _guard(() => d.createFolder(
        folder.isEmpty ? name : '$folder/${DriveController.cleanPath(name)}'));
  }

  Future<String?> _pickFolder() {
    final options = ['', ...d.allFolders.toList()..sort()];
    return showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Move to'),
        children: [
          SizedBox(
            width: 360,
            height: 320,
            child: ListView(children: [
              for (final f in options)
                ListTile(
                  dense: true,
                  leading: Icon(f.isEmpty ? Icons.home : Icons.folder),
                  title: Text(f.isEmpty ? 'All files (top level)' : f),
                  onTap: () => Navigator.pop(context, f),
                ),
            ]),
          ),
        ],
      ),
    );
  }

  Future<void> _move(Set<String> ids) async {
    final target = await _pickFolder();
    if (target == null) return;
    await _guard(() => d.moveEntries(ids, target));
    setState(selected.clear);
  }

  Future<void> _addToAlbum(Set<String> ids) async {
    final name = await pickAlbum(context, d);
    if (name == null) return;
    await d.addToAlbum(ids, name);
    if (!mounted) return;
    _toast('Added to "$name"');
    setState(selected.clear);
  }

  Future<void> _delete(Set<String> ids) async {
    final label = '${ids.length} file${ids.length == 1 ? '' : 's'}';
    // Many files at once: say exactly how many, and ask more firmly.
    final level = d.deleteLevel(ids, permanent: inTrash);
    if (level != DeleteLevel.normal) {
      final ok = await confirmBigDelete(
        context,
        level: level,
        permanent: inTrash,
        count: ids.length,
        total: d.completeCount,
        bytes: d.bytesOf(ids),
      );
      if (!ok) return;
      if (inTrash) {
        await _guard(() => d.deleteEntries(ids, confirmedMass: true));
      } else {
        await _guard(() => d.trashEntries(ids));
      }
      setState(selected.clear);
      return;
    }
    if (inTrash) {
      final ok = await _confirm(
        'Delete $label for good?',
        'They are removed from the vault, the mirror and the index. '
            'This cannot be undone.',
        action: 'Delete forever',
      );
      if (!ok) return;
      await _guard(() => d.deleteEntries(ids));
    } else {
      final ok = await _confirm(
        'Move $label to the Trash?',
        'You can put them back within 30 days.',
        action: 'Move to Trash',
      );
      if (!ok) return;
      await _guard(() => d.trashEntries(ids));
    }
    setState(selected.clear);
  }

  Future<void> _emptyTrash() async {
    final ids = [for (final e in d.trashed) e.id];
    final level = d.deleteLevel(ids, permanent: true);
    if (level != DeleteLevel.normal) {
      final ok = await confirmBigDelete(
        context,
        level: level,
        permanent: true,
        count: ids.length,
        total: d.completeCount,
        bytes: d.bytesOf(ids),
      );
      if (ok) await _guard(() => d.emptyTrash(confirmedMass: true));
      return;
    }
    final ok = await _confirm(
      'Empty the Trash?',
      'Everything in it is removed from the vault, the mirror and the '
          'index. This cannot be undone.',
      action: 'Empty Trash',
    );
    if (ok) await _guard(d.emptyTrash);
  }

  Future<void> _rename(DriveEntry e) async {
    final name = await _ask('Rename file', 'Name', initial: e.name);
    if (name != null) await _guard(() => d.renameEntry(e.id, name));
  }

  Future<void> _restore(DriveEntry e) async {
    _toast('Restoring ${e.name}…');
    try {
      if (AndroidFolderImport.supported) {
        final saved = await AndroidFolderImport.pickFolderAndSave(d, e);
        if (saved != null) _toast('Restored to $saved');
        return;
      }
      final dir = await FilePicker.getDirectoryPath();
      if (dir == null) return;
      _toast('Restored to ${await d.restore(e, dir)}');
    } catch (err) {
      _toast('Restore failed: $err');
    }
  }

  Future<void> _openExternally(DriveEntry e) async {
    try {
      // With the drive mounted, videos play straight from it: they start at
      // once and are not downloaded in full first.
      final root = d.driveRoot;
      if (root != null && Platform.isWindows && categoryOf(e.name) == 'videos') {
        final relative = [
          if (e.folder.isNotEmpty) e.folder.replaceAll('/', '\\'),
          e.name,
        ].join('\\');
        await Process.start('cmd', ['/c', 'start', '', '$root\\$relative']);
        return;
      }
      final file = await d.previewFile(e);
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', file.path]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [file.path]);
      } else {
        _toast('Saved in the preview cache: ${file.path}');
      }
    } catch (err) {
      _toast('Could not open: $err');
    }
  }

  Future<void> _folderMenu(String path) async {
    final action = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(_label(path)),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'rename'),
            child: const Text('Rename'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'offline'),
            child: Text(d.offlineFolders.contains(DriveController.cleanPath(path))
                ? 'Stop keeping on this device'
                : 'Keep on this device'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'delete'),
            child: const Text('Delete (must be empty)'),
          ),
        ],
      ),
    );
    if (action == 'offline') {
      if (d.offlineFolders.contains(DriveController.cleanPath(path))) {
        await d.removeFolderOffline(path);
        _toast('Removed from this device. Everything is still in your drive.');
      } else {
        await d.keepFolderOffline(path);
        _toast('Saving this folder on this device. New files in it are added too.');
      }
    } else if (action == 'rename') {
      final name = await _ask('Rename folder', 'Name', initial: _label(path));
      if (name == null || name.trim().isEmpty) return;
      final parent = path.contains('/')
          ? path.substring(0, path.lastIndexOf('/'))
          : '';
      final clean = DriveController.cleanPath(name);
      await _guard(
          () => d.renameFolder(path, parent.isEmpty ? clean : '$parent/$clean'));
    } else if (action == 'delete') {
      await _guard(() => d.deleteFolder(path));
    }
  }

  /// What the full-screen viewer pages through: the media in view.
  List<DriveEntry> _viewerEntries() {
    if (mode == ViewMode.wall) return _wallEntries();
    return [
      for (final i in _items())
        if (!i.isFolder && const {'photos', 'videos'}.contains(categoryOf(i.entry!.name)))
          i.entry!,
    ];
  }

  void _openFile(DriveEntry e) {
    if (selected.isNotEmpty || selectMode) {
      _toggle(e);
      return;
    }
    if (const {'photos', 'videos'}.contains(categoryOf(e.name))) {
      final list = _viewerEntries();
      final at = list.indexWhere((x) => x.id == e.id);
      showMediaViewer(
        context,
        drive: d,
        entries: _viewerEntries,
        initialIndex: at < 0 ? 0 : at,
        onSave: _restore,
        onDelete: (x) => _delete({x.id}),
        onOpenExternally: _openExternally,
      );
      return;
    }
    if (openDocument(context, d, e)) return;
    showDialog<void>(
      context: context,
      builder: (context) => _FilePreview(
        drive: d,
        entry: e,
        onRestore: () => _restore(e),
        onOpen: () => _openExternally(e),
        onRename: () => _rename(e),
        onMove: () => _move({e.id}),
        onDelete: () => _delete({e.id}),
        onVersions: () => showVersions(context, d, e, onSave: _restore),
      ),
    );
  }

  void _toggle(DriveEntry e) {
    setState(() {
      if (!selected.remove(e.id)) selected.add(e.id);
    });
  }

  // ---- building ------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([d, ...widget.accounts]),
      builder: (context, _) {
        final ready = d.vault.step == AuthStep.ready;
        if (!ready || !d.isSetUp) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('Sign in your account and set up the drive in '
                  '"Upload and accounts" first.'),
            ),
          );
        }
        _readSettings();
        d.browsingFolder = folder;
        final items = _items();
        final atTop = folder.isEmpty &&
            !inTrash &&
            selected.isEmpty &&
            !selectMode &&
            !_searching;
        return Focus(
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) {
              return KeyEventResult.ignored;
            }
            Navigator.of(context).maybePop();
            return KeyEventResult.handled;
          },
          child: PopScope(
          canPop: atTop,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            setState(() {
              if (selected.isNotEmpty || selectMode) {
                selected.clear();
                selectMode = false;
              } else if (_searching) {
                query = '';
                _search.clear();
                filter.clear();
              } else if (inTrash) {
                inTrash = false;
              } else if (folder.contains('/')) {
                folder = folder.substring(0, folder.lastIndexOf('/'));
              } else {
                folder = '';
              }
            });
          },
          child: Stack(children: [
          Positioned.fill(
            child: Column(
          children: [
            _header(),
            if (d.previewStatus.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(d.previewStatus),
                ),
              ),
            Expanded(
              child: mode == ViewMode.wall
                  ? _wall()
                  : items.isEmpty
                      ? _emptyFor()
                      : _content(items),
            ),
          ],
          ),
          ),
          if (selected.isEmpty && !selectMode && MediaQuery.sizeOf(context).width < 760)
            Positioned(
              right: 20,
              bottom: 20,
              child: FloatingActionButton.extended(
                onPressed: _uploadSheet,
                icon: const Icon(Icons.add),
                label: const Text('Upload'),
              ).animate(autoPlay: !reduceMotion(context)).fadeIn(duration: 250.ms).scale(
                    begin: const Offset(0.9, 0.9),
                    end: const Offset(1, 1),
                    duration: 250.ms,
                  ),
            ),
        ]),
        ),
        );
      },
    );
  }

  /// A small picture fades in when it first appears instead of popping.
  static Widget _fadeIn(
      BuildContext context, Widget child, int? frame, bool immediately) {
    if (immediately) return child;
    return AnimatedOpacity(
      opacity: frame == null ? 0 : 1,
      duration: reduceMotion(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      child: child,
    );
  }

  Widget _emptyState({
    required IconData icon,
    required String title,
    required String subtitle,
    Widget? action,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.10),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 40, color: scheme.primary),
          ),
          const SizedBox(height: 20),
          Text(title,
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.65))),
          if (action != null) ...[const SizedBox(height: 20), action],
        ]),
      ).animate(
        autoPlay: !reduceMotion(context),
      ).fadeIn(duration: 300.ms).slideY(begin: 0.06, end: 0),
    );
  }

  Future<void> _uploadSheet() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.upload_file),
            title: const Text('Upload files'),
            subtitle: Text(folder.isEmpty ? 'Into the top level' : 'Into $folder'),
            onTap: () => Navigator.pop(context, 'files'),
          ),
          ListTile(
            leading: const Icon(Icons.drive_folder_upload),
            title: const Text('Upload a folder'),
            onTap: () => Navigator.pop(context, 'folder'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (choice == 'files') {
      final r = await FilePicker.pickFiles();
      final paths = [for (final f in r) if (f.path != null) f.path!];
      if (paths.isNotEmpty) {
        await d.addFiles(paths, into: folder);
        if (mounted) announceQueued(context, d, paths.length);
      }
    } else if (choice == 'folder') {
      await _uploadFolder();
    }
  }

  Future<void> _showFilters() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) {
          void change(void Function() fn) {
            setState(fn);
            setSheet(() {});
          }

          Widget chips<T>(List<(String, T)> options, bool Function(T) selected, void Function(T) toggle) =>
              Wrap(spacing: 8, runSpacing: 4, children: [
                for (final (label, value) in options)
                  FilterChip(
                    label: Text(label),
                    selected: selected(value),
                    onSelected: (_) => change(() => toggle(value)),
                  ),
              ]);

          Widget heading(String t) => Padding(
                padding: const EdgeInsets.only(top: 14, bottom: 6),
                child: Text(t, style: const TextStyle(fontWeight: FontWeight.w600)),
              );

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Expanded(child: Text('Narrow the search', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
                  TextButton(
                    onPressed: filter.active ? () => change(filter.clear) : null,
                    child: const Text('Clear all'),
                  ),
                ]),
                heading('Type'),
                chips<String>(
                  const [('Photos', 'photos'), ('Videos', 'videos'), ('Documents', 'docs'), ('Other', 'other')],
                  filter.kinds.contains,
                  (k) {
                    final next = {...filter.kinds};
                    if (!next.remove(k)) next.add(k);
                    filter.kinds = next;
                  },
                ),
                heading('When'),
                chips<DateFilter>(
                  const [
                    ('Past week', DateFilter.week),
                    ('Past month', DateFilter.month),
                    ('Past year', DateFilter.year),
                  ],
                  (v) => filter.date == v,
                  (v) => filter.date = filter.date == v ? DateFilter.any : v,
                ),
                heading('Size'),
                chips<SizeFilter>(
                  const [
                    ('Over 10 MB', SizeFilter.over10),
                    ('Over 100 MB', SizeFilter.over100),
                    ('Over 1 GB', SizeFilter.over1000),
                  ],
                  (v) => filter.size == v,
                  (v) => filter.size = filter.size == v ? SizeFilter.any : v,
                ),
                heading('Other'),
                Wrap(spacing: 8, children: [
                  FilterChip(
                    label: const Text('Starred'),
                    selected: filter.starredOnly,
                    onSelected: (v) => change(() => filter.starredOnly = v),
                  ),
                  if (d.mirrorReady)
                    FilterChip(
                      label: const Text('Not in both accounts yet'),
                      selected: filter.oneCopyOnly,
                      onSelected: (v) => change(() => filter.oneCopyOnly = v),
                    ),
                ]),
                if (d.albumList.isNotEmpty) ...[
                  heading('In album'),
                  chips<String>(
                    [for (final a in d.albumList) (a, a)],
                    (a) => filter.album == a,
                    (a) => filter.album = filter.album == a ? null : a,
                  ),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Show results'),
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  // ---- Header ---------------------------------------------------------------

  Widget _searchField(ColorScheme scheme) {
    return TextField(
      controller: _search,
      decoration: InputDecoration(
        hintText: 'Search your files',
        prefixIcon: const Icon(Icons.search),
        filled: true,
        fillColor: scheme.surfaceContainer,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28),
          borderSide: BorderSide(color: scheme.outline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
          if (query.isNotEmpty)
            IconButton(
              tooltip: 'Clear search',
              icon: const Icon(Icons.close),
              onPressed: () => setState(() {
                query = '';
                _search.clear();
              }),
            ),
          IconButton(
            tooltip: filter.active ? 'Filters (${filter.count} on)' : 'Filters',
            icon: Badge(
              isLabelVisible: filter.active,
              label: Text('${filter.count}'),
              child: const Icon(Icons.tune),
            ),
            onPressed: _showFilters,
          ),
          const SizedBox(width: 4),
        ]),
      ),
      onChanged: (v) {
        // Wait for a pause in typing before filtering.
        _searchTimer?.cancel();
        _searchTimer = Timer(
          const Duration(milliseconds: 250),
          () => setState(() => query = v),
        );
      },
    );
  }

  /// Search and Upload on top; below them either where you are plus the
  /// tools, or, while selecting, what you can do with the selection.
  Widget _header() {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 760;
      final selecting = selectMode || selected.isNotEmpty;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: _searchField(scheme)),
            if (wide) ...[
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: _uploadSheet,
                icon: const Icon(Icons.add),
                label: const Text('Upload'),
              ),
            ],
          ]),
          const SizedBox(height: 8),
          AnimatedSwitcher(
            duration: reduceMotion(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            child: KeyedSubtree(
              key: ValueKey(selecting ? 'select' : inTrash ? 'trash' : 'browse'),
              child: selecting
                  ? _selectionHeader(wide)
                  : inTrash
                      ? _trashBanner()
                      : _commandRow(wide),
            ),
          ),
        ]),
      );
    });
  }

  Widget _commandRow(bool wide) {
    final crumbs = _crumbs();
    final tools = _tools(wide);
    if (wide) {
      return SizedBox(
        height: 48,
        child: Row(children: [Expanded(child: crumbs), const SizedBox(width: 8), tools]),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(height: 44, child: crumbs),
      Align(
        alignment: Alignment.centerRight,
        child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: tools),
      ),
    ]);
  }

  /// View, sort, zoom and the everyday actions, grouped in one rounded bar.
  Widget _tools(bool wide) {
    final scheme = Theme.of(context).colorScheme;
    Widget menuLabel(IconData icon, String text) => Padding(
          padding: EdgeInsets.symmetric(horizontal: wide ? 10 : 8, vertical: 10),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 20),
            if (wide) ...[
              const SizedBox(width: 6),
              Text(text),
              const Icon(Icons.arrow_drop_down, size: 20),
            ],
          ]),
        );
    final divider = Container(
      width: 1,
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      color: scheme.outlineVariant,
    );
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        PopupMenuButton<ViewMode>(
          tooltip: 'View: ${mode.label}',
          initialValue: mode,
          onSelected: (m) {
            setState(() => mode = m);
            d.setUi('viewMode', m.name);
          },
          itemBuilder: (context) => [
            for (final m in ViewMode.values)
              PopupMenuItem(
                value: m,
                child: Row(children: [
                  Icon(m.icon, size: 20),
                  const SizedBox(width: 12),
                  Text(m.label),
                ]),
              ),
          ],
          child: menuLabel(mode.icon, mode.label),
        ),
        PopupMenuButton<SortKey>(
          tooltip: 'Sort by ${sortKey.name}',
          onSelected: (k) {
            setState(() {
              if (k == sortKey) {
                ascending = !ascending;
              } else {
                sortKey = k;
                ascending = true;
              }
            });
            d.setUi('sortKey', sortKey.name);
            d.setUi('ascending', '$ascending');
          },
          itemBuilder: (context) => [
            for (final k in SortKey.values)
              PopupMenuItem(
                value: k,
                child: Text('${k.name[0].toUpperCase()}${k.name.substring(1)}'
                    '${k == sortKey ? (ascending ? '   ▲' : '   ▼') : ''}'),
              ),
          ],
          child: menuLabel(
            ascending ? Icons.arrow_upward : Icons.arrow_downward,
            'Sort: ${sortKey.name[0].toUpperCase()}${sortKey.name.substring(1)}',
          ),
        ),
        if (mode == ViewMode.wall) ...[
          divider,
          Icon(Icons.photo_size_select_small, size: 16, color: scheme.outline),
          SizedBox(
            width: wide ? 120 : 90,
            child: Slider(
              min: 60,
              max: _maxWallZoom,
              value: wallHeight,
              onChanged: (v) => setState(() => wallHeight = v),
              onChangeEnd: (v) => d.setUi('wallHeight', '$v'),
            ),
          ),
          Icon(Icons.photo_size_select_large, size: 16, color: scheme.outline),
        ],
        divider,
        IconButton(
          tooltip: 'New folder',
          icon: const Icon(Icons.create_new_folder_outlined),
          onPressed: _newFolder,
        ),
        IconButton(
          tooltip: 'Select files',
          icon: const Icon(Icons.checklist),
          onPressed: () => setState(() => selectMode = true),
        ),
        IconButton(
          tooltip: 'Trash',
          icon: Badge(
            isLabelVisible: d.trashed.isNotEmpty,
            label: Text('${d.trashed.length}'),
            child: const Icon(Icons.delete_outline),
          ),
          onPressed: () => setState(() {
            inTrash = true;
            selected.clear();
            selectMode = false;
          }),
        ),
        PopupMenuButton<String>(
          tooltip: 'More',
          onSelected: (v) {
            if (v == 'photos') d.buildThumbnails();
            if (v == 'videos') d.buildVideoThumbnails().then(_toast);
            if (v == 'sync') d.syncIndex().then(_toast);
          },
          itemBuilder: (context) => const [
            PopupMenuItem(value: 'photos', child: Text('Make missing photo previews')),
            PopupMenuItem(
                value: 'videos', child: Text('Make missing video previews (downloads them)')),
            PopupMenuItem(value: 'sync', child: Text('Sync with Telegram')),
          ],
        ),
      ]),
    );
  }

  Widget _trashBanner() {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        const Icon(Icons.delete_outline),
        const SizedBox(width: 10),
        Expanded(
          child: Text(d.purgeHeld > 0
              ? '${d.purgeHeld} old files are waiting to be removed. They were '
                  'not deleted automatically because there are so many. '
                  'Look through them, then empty the Trash yourself.'
              : 'Trash: files are removed for good after 30 days'),
        ),
        TextButton(
          onPressed: d.trashed.isEmpty ? null : _emptyTrash,
          child: const Text('Empty Trash'),
        ),
        FilledButton.tonal(
          onPressed: () => setState(() {
            inTrash = false;
            selected.clear();
            selectMode = false;
          }),
          child: const Text('Back to files'),
        ),
      ]),
    );
  }

  /// Where you are, as steps you can click.
  Widget _crumbs() {
    final parts = folder.isEmpty ? <String>[] : folder.split('/');
    return ListView(
      scrollDirection: Axis.horizontal,
      children: [
        TextButton.icon(
          onPressed: () => setState(() => folder = ''),
          icon: const Icon(Icons.home_outlined, size: 18),
          label: const Text('All files'),
        ),
        for (var i = 0; i < parts.length; i++) ...[
          const Center(child: Icon(Icons.chevron_right, size: 18)),
          TextButton(
            onPressed: () => setState(() => folder = parts.take(i + 1).join('/')),
            child: Text(parts[i]),
          ),
        ],
      ],
    );
  }

  /// What you can do with the chosen files, with words, at the top.
  Widget _selectionHeader(bool wide) {
    final scheme = Theme.of(context).colorScheme;
    final none = selected.isEmpty;
    final one = selected.length == 1
        ? d.state.entries.where((e) => e.id == selected.first).firstOrNull
        : null;
    Widget action(IconData icon, String label, VoidCallback? onTap) => wide
        ? TextButton.icon(onPressed: onTap, icon: Icon(icon, size: 20), label: Text(label))
        : IconButton(tooltip: label, icon: Icon(icon), onPressed: onTap);
    void clear() => setState(() {
          selected.clear();
          selectMode = false;
        });
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      height: 52,
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        IconButton(tooltip: 'Done selecting', icon: const Icon(Icons.close), onPressed: clear),
        Expanded(
          child: Text(
            none ? 'Select items' : '${selected.length} selected',
            style: const TextStyle(fontWeight: FontWeight.w600),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Flexible(
          flex: 3,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            reverse: true,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              action(Icons.select_all, 'Select all', () {
                setState(() => selected
                  ..clear()
                  ..addAll(inTrash
                      ? d.trashed.map((e) => e.id)
                      : mode == ViewMode.wall
                          ? _wallEntries().map((e) => e.id)
                          : [for (final i in _items()) if (!i.isFolder) i.entry!.id]));
              }),
              if (inTrash) ...[
                action(Icons.restore_from_trash, 'Put back', none
                    ? null
                    : () async {
                        await _guard(() => d.restoreFromTrash(Set.of(selected)));
                        clear();
                      }),
                action(Icons.delete_forever, 'Delete forever',
                    none ? null : () => _delete(Set.of(selected))),
              ] else ...[
                action(Icons.drive_file_move_outlined, 'Move',
                    none ? null : () => _move(Set.of(selected))),
                action(Icons.photo_album_outlined, 'Add to album',
                    none ? null : () => _addToAlbum(Set.of(selected))),
                () {
                  final chosen = [
                    for (final e in d.state.entries)
                      if (selected.contains(e.id)) e,
                  ];
                  final allKept = chosen.isNotEmpty && chosen.every(d.isChosenOffline);
                  return action(
                    allKept ? Icons.cloud_off_outlined : Icons.download_for_offline_outlined,
                    allKept ? 'Remove from this device' : 'Keep on this device',
                    none
                        ? null
                        : () async {
                            if (allKept) {
                              await d.removeOffline(chosen.map((e) => e.id));
                              _toast('Removed from this device. They are still in your drive.');
                            } else {
                              await d.keepOffline(chosen.map((e) => e.id));
                              _toast('Saving ${chosen.length} on this device…');
                            }
                            clear();
                          },
                  );
                }(),
                if (one != null) action(Icons.download_outlined, 'Save copy', () => _restore(one)),
                if (one != null) action(Icons.drive_file_rename_outline, 'Rename', () => _rename(one)),
                if (one != null && d.versionsOfEntry(one).length > 1)
                  action(Icons.history, 'Versions',
                      () => showVersions(context, d, one, onSave: _restore)),
                action(Icons.delete_outline, 'Move to Trash',
                    none ? null : () => _delete(Set.of(selected))),
              ],
            ]),
          ),
        ),
      ]),
    );
  }

  Future<void> _uploadFolder() async {
    final dir = AndroidFolderImport.supported
        ? await AndroidFolderImport.pickFolderToLocalCache()
        : await FilePicker.getDirectoryPath();
    if (dir == null) return;
    final before = d.queue.length;
    await d.addFolder(dir, into: folder);
    if (mounted) announceQueued(context, d, d.queue.length - before);
  }

  Widget _content(List<_Item> items) {
    switch (mode) {
      case ViewMode.list:
        return ListView.builder(
          padding: const EdgeInsets.only(bottom: 96),
          itemCount: items.length,
          itemBuilder: (context, i) => _row(items[i], dense: false),
        );
      case ViewMode.compact:
        return ListView.builder(
          padding: const EdgeInsets.only(bottom: 96),
          itemCount: items.length,
          itemBuilder: (context, i) => _row(items[i], dense: true),
        );
      case ViewMode.details:
        return Column(children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Row(children: [
              SizedBox(width: 36),
              Expanded(flex: 4, child: Text('Name')),
              Expanded(flex: 1, child: Text('Type')),
              Expanded(flex: 1, child: Text('Size')),
              Expanded(flex: 2, child: Text('Added')),
              Expanded(flex: 1, child: Text('Lock')),
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 96),
              itemCount: items.length,
              itemBuilder: (context, i) => _detailsRow(items[i]),
            ),
          ),
        ]);
      case ViewMode.iconsSmall:
        return _grid(items, extent: 96, thumbs: false);
      case ViewMode.iconsLarge:
        return _grid(items, extent: 150, thumbs: false);
      case ViewMode.thumbnails:
        return _grid(items, extent: 190, thumbs: true);
      case ViewMode.gallery:
        return _gallery(items);
      case ViewMode.wall:
        return _wall();
    }
  }

  Widget _leading(_Item item, double size, {bool thumbs = true}) {
    if (item.isFolder) {
      return Icon(Icons.folder, size: size, color: AppTheme.folder(context));
    }
    final e = item.entry!;
    final thumb = thumbs ? d.thumbOf(e) : null;
    if (thumb != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.memory(thumb,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: 400,
            gaplessPlayback: true,
            frameBuilder: (c, child, frame, sync) => _fadeIn(c, child, frame, sync)),
      );
    }
    return Icon(iconFor(e), size: size, color: Theme.of(context).colorScheme.primary);
  }

  Widget _row(_Item item, {required bool dense}) {
    // Tight rows suit a mouse; fingers need the full row height.
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final e = item.entry;
    final isSelected = e != null && selected.contains(e.id);
    return ListTile(
      dense: dense && wide,
      selected: isSelected,
      visualDensity: dense && wide ? VisualDensity.compact : null,
      leading: SizedBox(
        width: dense ? 28 : 48,
        height: dense ? 28 : 48,
        child: Center(child: _leading(item, dense ? 24 : 44)),
      ),
      title: Text(item.isFolder ? _label(item.folder!) : e!.name,
          overflow: TextOverflow.ellipsis),
      subtitle: dense
          ? null
          : Text(item.isFolder
              ? 'Folder'
              : '${formatSize(e!.size)}  ·  ${_date(e)}'
                  '${e.encrypted ? '  ·  encrypted' : ''}'
                  '${_searching && e.folder.isNotEmpty ? '  ·  ${e.folder}' : ''}'),
      trailing: dense && e != null ? Text(formatSize(e.size)) : null,
      onTap: () => item.isFolder
          ? setState(() {
              folder = item.folder!;
              query = '';
              _search.clear();
            })
          : _openFile(e!),
      onLongPress: () => item.isFolder ? _folderMenu(item.folder!) : _toggle(e!),
    );
  }

  Widget _detailsRow(_Item item) {
    // Tight rows suit a mouse; fingers need the full row height.
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final e = item.entry;
    final isSelected = e != null && selected.contains(e.id);
    return InkWell(
      onTap: () => item.isFolder
          ? setState(() {
              folder = item.folder!;
              query = '';
              _search.clear();
            })
          : _openFile(e!),
      onLongPress: () => item.isFolder ? _folderMenu(item.folder!) : _toggle(e!),
      child: Container(
        color: isSelected ? Theme.of(context).colorScheme.primaryContainer : null,
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: wide ? 6 : 13),
        child: Row(children: [
          SizedBox(width: 36, child: _leading(item, 22, thumbs: false)),
          Expanded(
            flex: 4,
            child: Text(item.isFolder ? _label(item.folder!) : e!.name,
                overflow: TextOverflow.ellipsis),
          ),
          Expanded(
              flex: 1,
              child: Text(item.isFolder ? 'Folder' : _ext(e!.name).toUpperCase())),
          Expanded(flex: 1, child: Text(item.isFolder ? '' : formatSize(e!.size))),
          Expanded(flex: 2, child: Text(item.isFolder ? '' : _date(e!))),
          Expanded(
            flex: 1,
            child: item.isFolder
                ? const SizedBox()
                : Icon(e!.encrypted ? Icons.lock : Icons.lock_open, size: 16),
          ),
        ]),
      ),
    );
  }

  Widget _grid(List<_Item> items, {required double extent, required bool thumbs}) {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: extent,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: thumbs ? 0.88 : 0.82,
      ),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        final e = item.entry;
        final isSelected = e != null && selected.contains(e.id);
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => item.isFolder
              ? setState(() {
                  folder = item.folder!;
                  query = '';
                  _search.clear();
                })
              : _openFile(e!),
          onSecondaryTap: () =>
              item.isFolder ? _folderMenu(item.folder!) : _toggle(e!),
          onLongPress: () =>
              item.isFolder ? _folderMenu(item.folder!) : _toggle(e!),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: isSelected
                  ? Theme.of(context).colorScheme.primaryContainer
                  : null,
              border: Border.all(
                color: isSelected
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
                width: 2,
              ),
            ),
            padding: const EdgeInsets.all(6),
            child: Column(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, c) => Center(
                      child: thumbs && e != null && d.thumbOf(e) != null
                          ? SizedBox(
                              width: c.maxWidth,
                              height: c.maxHeight,
                              child: _leading(item, c.maxWidth, thumbs: true),
                            )
                          : _leading(item, (c.maxHeight * 0.8).clamp(24, 120),
                              thumbs: thumbs),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  item.isFolder ? _label(item.folder!) : e!.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ---- Media wall --------------------------------------------------------------

  /// Photos and videos directly in this folder (not its subfolders: those
  /// get their own folder row, same as every other view).
  List<DriveEntry> _wallEntries() {
    final base = DriveController.cleanPath(folder);
    final source = inTrash ? d.trashed : d.liveEntries;
    final out = source.where((e) {
      final kind = categoryOf(e.name);
      if (kind != 'photos' && kind != 'videos') return false;
      if (_searching) return _passes(e);
      if (inTrash) return true;
      return DriveController.cleanPath(e.folder) == base;
    }).toList();
    out.sort((a, b) {
      final r = switch (sortKey) {
        SortKey.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        SortKey.date => a.uploadedAt.compareTo(b.uploadedAt),
        SortKey.size => a.size.compareTo(b.size),
        SortKey.type => _ext(a.name).compareTo(_ext(b.name)),
      };
      return ascending ? r : -r;
    });
    return out;
  }

  /// Shape of a picture. Unknown shapes are treated as 4:3 until the small
  /// picture has been read, and are then remembered.
  double _aspect(DriveEntry e) => (e.aspect ?? 1.333).clamp(0.35, 4.0);

  /// Packs pictures into rows of equal height that fill the width exactly:
  /// no gaps, nothing cropped, nothing stretched.
  List<_WallRow> _justify(List<DriveEntry> items, double width, double target) {
    final rows = <_WallRow>[];
    var current = <DriveEntry>[];
    var total = 0.0;
    for (final e in items) {
      current.add(e);
      total += _aspect(e);
      if (total * target >= width) {
        rows.add(_WallRow(current, width / total, full: true));
        current = [];
        total = 0;
      }
    }
    if (current.isNotEmpty) {
      rows.add(_WallRow(current, math.min(target, width / total), full: false));
    }
    return rows;
  }

  double _pinchDistance() {
    final points = _pointers.values.take(2).toList();
    return (points[0] - points[1]).distance;
  }

  void _zoomTo(double value, {bool save = false}) {
    final next = value.clamp(60.0, _maxWallZoom);
    if ((next - wallHeight).abs() < 1 && !save) return;
    setState(() => wallHeight = next);
    if (save) d.setUi('wallHeight', '$next');
  }

  Widget _emptyFor({bool media = false}) {
    if (_searching) {
      return _emptyState(
        icon: Icons.search_off,
        title: 'Nothing matches "$query"',
        subtitle: 'Try a different word. Search looks at names and folders on this device.',
      );
    }
    if (inTrash) {
      return _emptyState(
        icon: Icons.delete_outline,
        title: 'The Trash is empty',
        subtitle: 'Deleted files wait here for 30 days before they are removed for good.',
      );
    }
    return _emptyState(
      icon: media ? Icons.photo_library_outlined : Icons.folder_open,
      title: media ? 'No photos or videos here yet' : 'This folder is empty',
      subtitle: 'Drop files anywhere in the window, or press Upload.',
      action: FilledButton.icon(
        onPressed: _uploadSheet,
        icon: const Icon(Icons.add),
        label: const Text('Upload'),
      ),
    );
  }

  Widget _folderChips() {
    if (_searching || inTrash) return const SizedBox.shrink();
    final folders = d.subfolders(folder);
    if (folders.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final f in folders)
            GestureDetector(
              onLongPress: () => _folderMenu(f),
              onSecondaryTap: () => _folderMenu(f),
              child: ActionChip(
                avatar: Icon(Icons.folder, size: 18, color: AppTheme.folder(context)),
                label: Text(_label(f)),
                onPressed: () => setState(() {
                  folder = f;
                  query = '';
                  _search.clear();
                }),
              ),
            ),
        ],
      ),
    );
  }

  Widget _wall() {
    final entries = _wallEntries();
    final chips = _folderChips();
    if (entries.isEmpty) {
      return Column(children: [chips, Expanded(child: _emptyFor(media: true))]);
    }
    return Column(children: [
      chips,
      Expanded(child: _wallList(entries)),
    ]);
  }

  Widget _wallList(List<DriveEntry> entries) {
    return LayoutBuilder(builder: (context, constraints) {
      final rows = _justify(entries, constraints.maxWidth, wallHeight);
      return Listener(
        onPointerDown: (e) {
          _pointers[e.pointer] = e.position;
          if (_pointers.length == 2) {
            _pinchStartDistance = _pinchDistance();
            _pinchStartHeight = wallHeight;
            setState(() => _pinching = true);
          }
        },
        onPointerMove: (e) {
          if (!_pointers.containsKey(e.pointer)) return;
          _pointers[e.pointer] = e.position;
          if (_pointers.length == 2 && _pinchStartDistance > 0) {
            _zoomTo(_pinchStartHeight * _pinchDistance() / _pinchStartDistance);
          }
        },
        onPointerUp: _pinchEnd,
        onPointerCancel: _pinchEnd,
        // Two-finger pinch on a touchpad.
        onPointerPanZoomStart: (_) => _pinchStartHeight = wallHeight,
        onPointerPanZoomUpdate: (e) {
          if ((e.scale - 1).abs() > 0.01) _zoomTo(_pinchStartHeight * e.scale);
        },
        onPointerPanZoomEnd: (_) => _zoomTo(wallHeight, save: true),
        // Ctrl and the mouse wheel zoom instead of scrolling.
        onPointerSignal: (event) {
          if (event is PointerScrollEvent &&
              HardwareKeyboard.instance.isControlPressed) {
            final offset = _wallScroll.hasClients ? _wallScroll.offset : 0.0;
            _zoomTo(wallHeight * (event.scrollDelta.dy > 0 ? 0.9 : 1.1), save: true);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (_wallScroll.hasClients) _wallScroll.jumpTo(offset);
            });
          }
        },
        child: ListView.builder(
          controller: _wallScroll,
          padding: const EdgeInsets.only(bottom: 96),
          physics: _pinching ? const NeverScrollableScrollPhysics() : null,
          itemCount: rows.length,
          itemBuilder: (context, i) => _wallRow(rows[i]),
        ),
      );
    });
  }

  void _pinchEnd(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2 && _pinching) {
      setState(() => _pinching = false);
      d.setUi('wallHeight', '$wallHeight');
    }
  }

  Widget _wallRow(_WallRow row) {
    return SizedBox(
      height: row.height,
      child: Row(children: [
        for (final e in row.items)
          row.full
              ? Expanded(
                  flex: (_aspect(e) * 10000).round(),
                  child: _wallTile(e),
                )
              : SizedBox(width: _aspect(e) * row.height, child: _wallTile(e)),
      ]),
    );
  }

  Widget _wallTile(DriveEntry e) {
    final thumb = d.thumbOf(e);
    final isSelected = selected.contains(e.id);
    final video = categoryOf(e.name) == 'videos';
    return _Pressable(
      label: '${e.name}, ${formatSize(e.size)}${video ? ', video' : ''}',
      selected: isSelected,
      onTap: () => _openFile(e),
      onLongPress: () => _toggle(e),
      onSecondaryTap: () => _toggle(e),
      child: Stack(fit: StackFit.expand, children: [
        ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerHighest),
        if (thumb != null)
          Image.memory(thumb,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              cacheWidth: 600,
              frameBuilder: (c, child, frame, sync) => _fadeIn(c, child, frame, sync))
        else
          Center(
            child: Icon(video ? Icons.videocam : Icons.image,
                color: Theme.of(context).colorScheme.outline),
          ),
        if (video)
          const Positioned(
            right: 6,
            bottom: 6,
            child: Icon(Icons.play_circle_fill, color: Colors.white, size: 22),
          ),
        if (isSelected)
          ColoredBox(
            color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
            child: const Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: EdgeInsets.all(6),
                child: Icon(Icons.check_circle, color: Colors.white),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _gallery(List<_Item> items) {
    final files = [for (final i in items) if (!i.isFolder) i.entry!];
    final folders = [for (final i in items) if (i.isFolder) i.folder!];
    DriveEntry? current;
    if (files.isNotEmpty) {
      current = files.firstWhere(
        (e) => e.id == galleryId,
        orElse: () => files.first,
      );
    }
    final index = current == null ? 0 : files.indexOf(current);
    return Column(
      children: [
        if (folders.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: [
                for (final f in folders)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(
                      avatar: const Icon(Icons.folder, size: 18),
                      label: Text(_label(f)),
                      onPressed: () => setState(() {
                        folder = f;
                        galleryId = null;
                      }),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: current == null
              ? const Center(child: Text('No files here, only folders.'))
              : Row(children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left, size: 36),
                    onPressed: index > 0
                        ? () => setState(() => galleryId = files[index - 1].id)
                        : null,
                  ),
                  Expanded(
                    child: _FileView(
                      drive: d,
                      entry: current,
                      neighbors: [
                        if (index > 0) files[index - 1],
                        if (index < files.length - 1) files[index + 1],
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_right, size: 36),
                    onPressed: index < files.length - 1
                        ? () => setState(() => galleryId = files[index + 1].id)
                        : null,
                  ),
                ]),
        ),
        if (current != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${current.name}  ·  ${formatSize(current.size)}'),
              TextButton(onPressed: () => _openFile(current!), child: const Text('Actions')),
            ]),
          ),
        SizedBox(
          height: 96,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            itemCount: files.length,
            itemBuilder: (context, i) {
              final e = files[i];
              final active = e.id == current?.id;
              return GestureDetector(
                onTap: () => setState(() => galleryId = e.id),
                child: Container(
                  width: 80,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: active
                          ? Theme.of(context).colorScheme.primary
                          : Colors.transparent,
                      width: 3,
                    ),
                  ),
                  child: Center(child: _leading(_Item.file(e), 64)),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// A large view of one file: the picture for images, a big icon otherwise.
class _FileView extends StatefulWidget {
  const _FileView({
    required this.drive,
    required this.entry,
    this.neighbors = const [],
  });
  final DriveController drive;
  final DriveEntry entry;

  /// Pictures likely to be opened next; fetched ahead of time.
  final List<DriveEntry> neighbors;

  @override
  State<_FileView> createState() => _FileViewState();
}

class _FileViewState extends State<_FileView> {
  Future<Uint8List>? _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_FileView old) {
    super.didUpdateWidget(old);
    if (old.entry.id != widget.entry.id) _load();
  }

  void _load() {
    if (isImageName(widget.entry.name)) {
      _future = widget.drive.previewBytes(widget.entry);
      for (final n in widget.neighbors) {
        widget.drive.prefetchPreview(n);
      }
    } else {
      _future = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    if (_future == null && categoryOf(entry.name) == 'videos') {
      final poster = widget.drive.thumbOf(entry);
      if (poster != null) {
        return Stack(alignment: Alignment.center, children: [
          Positioned.fill(child: Image.memory(poster, fit: BoxFit.contain)),
          const Icon(Icons.play_circle_fill, size: 72, color: Colors.white70),
        ]);
      }
    }
    if (_future == null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(iconFor(entry), size: 96, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 8),
          const Text('No preview for this type. Use Restore or Open.'),
        ]),
      );
    }
    return FutureBuilder<Uint8List>(
      key: ValueKey(entry.id),
      future: _future,
      builder: (context, snap) {
        if (snap.hasData) {
          return InteractiveViewer(
            maxScale: 6,
            child: Image.memory(snap.data!,
                fit: BoxFit.contain, gaplessPlayback: true),
          );
        }
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        // The small picture shows at once while the larger one loads.
        final thumb = widget.drive.thumbOf(entry);
        return Stack(alignment: Alignment.center, children: [
          if (thumb != null)
            Positioned.fill(child: Image.memory(thumb, fit: BoxFit.contain)),
          const CircularProgressIndicator(),
        ]);
      },
    );
  }
}

class _FilePreview extends StatelessWidget {
  const _FilePreview({
    required this.drive,
    required this.entry,
    required this.onRestore,
    required this.onOpen,
    required this.onRename,
    required this.onMove,
    required this.onDelete,
    required this.onVersions,
  });
  final DriveController drive;
  final DriveEntry entry;
  final VoidCallback onRestore, onOpen, onRename, onMove, onDelete, onVersions;

  @override
  Widget build(BuildContext context) {
    void then(VoidCallback f) {
      Navigator.pop(context);
      f();
    }

    return AlertDialog(
      title: Text(entry.name, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 720,
        height: 460,
        child: Column(children: [
          Expanded(child: _FileView(drive: drive, entry: entry)),
          const SizedBox(height: 8),
          Text('${formatSize(entry.size)}  ·  added ${_date(entry)}  ·  '
              '${entry.encrypted ? 'encrypted' : 'not encrypted'}  ·  '
              '${entry.folder.isEmpty ? 'top level' : entry.folder}'),
        ]),
      ),
      actions: [
        if (drive.versionsOfEntry(entry).length > 1)
          TextButton(
            onPressed: () => then(onVersions),
            child: Text('Versions (${drive.versionsOfEntry(entry).length})'),
          ),
        TextButton(onPressed: () => then(onRename), child: const Text('Rename')),
        TextButton(onPressed: () => then(onMove), child: const Text('Move')),
        TextButton(onPressed: () => then(onDelete), child: const Text('Delete')),
        TextButton(onPressed: () => then(onRestore), child: const Text('Save copy')),
        if (Platform.isWindows || Platform.isMacOS)
          TextButton(onPressed: () => then(onOpen), child: const Text('Open')),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
