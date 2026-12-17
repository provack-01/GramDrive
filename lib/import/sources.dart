import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'takeout.dart';

/// Somewhere files can be imported from: a folder, or one or more ZIPs.
abstract class ImportSource {
  String get label;

  /// Every file inside, with "/" between folders.
  Future<List<ExportFile>> list();

  /// A small text file (a JSON sidecar), or null if it cannot be read.
  Future<String?> readText(String path);

  /// The file itself, if it already sits on disk and can be read in place.
  /// Null for files inside a ZIP.
  File? localFile(String path);

  /// Copies a file out to [dest] (needed for files inside a ZIP).
  Future<void> extractTo(String path, File dest);

  Future<void> close();
}

/// A folder on this computer, read in place: nothing is copied.
class FolderSource extends ImportSource {
  FolderSource(this.root);
  final String root;

  @override
  String get label => p.basename(root);

  @override
  Future<List<ExportFile>> list() async {
    final out = <ExportFile>[];
    await for (final e in Directory(root).list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      try {
        final s = await e.stat();
        out.add(ExportFile(
          p.relative(e.path, from: root).replaceAll('\\', '/'),
          s.size,
          modified: s.modified,
        ));
      } on FileSystemException {
        continue;
      }
    }
    return out;
  }

  @override
  File? localFile(String path) => File(p.join(root, path));

  @override
  Future<String?> readText(String path) async {
    try {
      final f = File(p.join(root, path));
      if (await f.length() > 1024 * 1024) return null;
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> extractTo(String path, File dest) async {
    await File(p.join(root, path)).copy(dest.path);
  }

  @override
  Future<void> close() async {}
}

/// A ZIP file. Only the list of what is inside is read up front; each file
/// is unpacked on demand, so a 50 GB ZIP never has to fit in memory.
class ZipSource extends ImportSource {
  ZipSource(this.zipPath);
  final String zipPath;

  InputFileStream? _input;
  final _entries = <String, ArchiveFile>{};

  @override
  String get label => p.basename(zipPath);

  static String _clean(String name) =>
      name.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty && s != '.').join('/');

  @override
  Future<List<ExportFile>> list() async {
    final input = InputFileStream(zipPath);
    _input = input;
    final archive = ZipDecoder().decodeStream(input);
    final out = <ExportFile>[];
    for (final f in archive.files) {
      if (!f.isFile || f.isSymbolicLink) continue;
      final path = _clean(f.name);
      // A path that climbs out of its folder is never trusted.
      if (path.isEmpty || path.split('/').contains('..')) continue;
      _entries[path] = f;
      out.add(ExportFile(
        path,
        f.size,
        modified: f.lastModTime > 0
            ? DateTime.fromMillisecondsSinceEpoch(f.lastModTime * 1000, isUtc: true)
            : null,
      ));
    }
    return out;
  }

  @override
  File? localFile(String path) => null;

  @override
  Future<String?> readText(String path) async {
    final f = _entries[path];
    if (f == null || f.size > 1024 * 1024) return null;
    try {
      final bytes = f.readBytes();
      return bytes == null ? null : utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> extractTo(String path, File dest) async {
    final f = _entries[path];
    if (f == null) throw FileSystemException('Not in the ZIP', path);
    await dest.parent.create(recursive: true);
    final out = OutputFileStream(dest.path);
    try {
      f.writeContent(out);
    } finally {
      await out.close();
    }
  }

  @override
  Future<void> close() async {
    _entries.clear();
    await _input?.close();
    _input = null;
  }
}

/// Several sources seen as one, as with an export split over many ZIPs.
class CombinedSource extends ImportSource {
  CombinedSource(this.parts, {String? name}) : _name = name;
  final List<ImportSource> parts;
  final String? _name;
  final _owner = <String, ImportSource>{};

  @override
  String get label => _name ?? (parts.length == 1 ? parts.first.label : '${parts.length} ZIP files');

  @override
  Future<List<ExportFile>> list() async {
    final all = <ExportFile>[];
    for (final s in parts) {
      for (final f in await s.list()) {
        // The same path in two ZIPs: the first one is used.
        if (_owner.containsKey(f.path)) continue;
        _owner[f.path] = s;
        all.add(f);
      }
    }
    return all;
  }

  @override
  File? localFile(String path) => _owner[path]?.localFile(path);

  @override
  Future<String?> readText(String path) async => _owner[path]?.readText(path);

  @override
  Future<void> extractTo(String path, File dest) async {
    final s = _owner[path];
    if (s == null) throw FileSystemException('Not found', path);
    await s.extractTo(path, dest);
  }

  @override
  Future<void> close() async {
    for (final s in parts) {
      await s.close();
    }
  }
}
