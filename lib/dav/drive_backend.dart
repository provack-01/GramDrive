import 'dart:io';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import 'dav_server.dart';

/// Shows the GramDrive file tree to the WebDAV server.
class DriveDavBackend implements DavBackend {
  DriveDavBackend(this.d);
  final DriveController d;

  static String _parent(String p) =>
      p.contains('/') ? p.substring(0, p.lastIndexOf('/')) : '';
  static String _name(String p) => p.split('/').last;

  DriveEntry? _entry(String path) {
    final name = _name(path);
    for (final e in d.entriesIn(_parent(path))) {
      if (e.name == name) return e;
    }
    return null;
  }

  UploadItem? _pending(String path) {
    final folder = _parent(path);
    final name = _name(path);
    for (final i in d.pendingStaged) {
      if (DriveController.cleanPath(i.folder) == folder && i.name == name) return i;
    }
    return null;
  }

  DateTime _time(DriveEntry e) =>
      DateTime.tryParse(e.uploadedAt)?.toUtc() ??
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  bool _isFolder(String path) => path.isEmpty || d.allFolders.contains(path);

  @override
  Future<DavNode?> stat(String path) async {
    if (_isFolder(path)) {
      return DavNode(name: path.isEmpty ? '' : _name(path), isFolder: true,
          modified: DateTime.now().toUtc());
    }
    final e = _entry(path);
    if (e != null) {
      return DavNode(name: e.name, isFolder: false, size: e.size, modified: _time(e));
    }
    final p = _pending(path);
    if (p != null) {
      return DavNode(name: p.name, isFolder: false, size: p.size,
          modified: DateTime.now().toUtc());
    }
    return null;
  }

  @override
  Future<List<DavNode>> list(String path) async {
    final now = DateTime.now().toUtc();
    final out = <DavNode>[
      for (final f in d.subfolders(path))
        DavNode(name: _name(f), isFolder: true, modified: now),
    ];
    final names = <String>{};
    for (final e in d.entriesIn(path)) {
      if (!names.add(e.name)) continue; // two files with one name: show one
      out.add(DavNode(name: e.name, isFolder: false, size: e.size, modified: _time(e)));
    }
    for (final p in d.pendingStaged) {
      if (DriveController.cleanPath(p.folder) != path || !names.add(p.name)) continue;
      out.add(DavNode(name: p.name, isFolder: false, size: p.size, modified: now));
    }
    return out;
  }

  @override
  Stream<List<int>> read(String path, int start, int end) {
    final e = _entry(path);
    if (e != null) return d.openRead(e, start, end);
    final p = _pending(path);
    if (p != null) return File(p.path).openRead(start, end);
    return Stream.error(const FileSystemException('Not found'));
  }

  @override
  Future<void> createFolder(String path) => d.createFolder(path);

  @override
  Future<void> put(String path, File staged, int size) =>
      d.stageUpload(_parent(path), _name(path), staged, size);

  @override
  Future<void> delete(String path) async {
    if (_isFolder(path)) return d.trashFolder(path);
    final e = _entry(path);
    if (e != null) return d.trashEntries([e.id]);
    final p = _pending(path);
    if (p != null) d.cancelItem(p);
  }

  @override
  Future<void> move(String from, String to) async {
    if (_isFolder(from)) return d.renameFolder(from, to);
    final e = _entry(from);
    if (e == null) return;
    if (_parent(from) != _parent(to)) await d.moveEntries([e.id], _parent(to));
    if (_name(from) != _name(to)) await d.renameEntry(e.id, _name(to));
  }
}
