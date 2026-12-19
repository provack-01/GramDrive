import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:saf_stream/saf_stream.dart';
import 'package:saf_util/saf_util.dart';

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';

class _Found {
  _Found(this.doc, this.relative);
  final SafDocumentFile doc;
  final String relative;
}

/// Bridges Android's Storage Access Framework with the rest of the app,
/// which reads and writes files by plain filesystem path. On Android a
/// picked folder's real path is often not directly readable or writable
/// (scoped storage), so its files are copied through a local cache instead.
class AndroidFolderImport {
  static final _saf = SafUtil();
  static final _stream = SafStream();

  static bool get supported => Platform.isAndroid;

  /// Lets the user pick a folder and copies its contents into a local cache
  /// folder, named after the one picked. Returns the local copy's path, or
  /// null if the user cancelled. Pass the result straight to code that
  /// expects a real folder path, such as [DriveController.addFolder].
  static Future<String?> pickFolderToLocalCache() async {
    final root = await _saf.pickDirectory(persistablePermission: true);
    if (root == null) return null;
    final found = <_Found>[];
    await _collect(root, '', found);
    final cacheRoot = p.join(
      (await getTemporaryDirectory()).path,
      'folder_import',
      '${DateTime.now().millisecondsSinceEpoch}',
      root.name,
    );
    for (final f in found) {
      final destPath = p.join(cacheRoot, f.relative);
      await Directory(p.dirname(destPath)).create(recursive: true);
      try {
        await _stream.copyToLocalFile(f.doc.uri, destPath);
      } catch (_) {
        // Skip what could not be copied; the rest of the folder still comes in.
      }
    }
    return cacheRoot;
  }

  /// Lets the user pick a folder to save [entry] into. Restores it into a
  /// local cache first, then copies it into the picked folder. Returns the
  /// saved file's name, or null if the user cancelled.
  static Future<String?> pickFolderAndSave(DriveController drive, DriveEntry entry) async {
    final root = await _saf.pickDirectory(writePermission: true, persistablePermission: true);
    if (root == null) return null;
    final cacheDir = p.join((await getTemporaryDirectory()).path, 'saf_export');
    final staged = await drive.restore(entry, cacheDir);
    try {
      final saved = await _stream.pasteLocalFile(
        staged,
        root.uri,
        p.basename(staged),
        'application/octet-stream',
      );
      return saved.fileName ?? p.basename(staged);
    } finally {
      unawaited(File(staged).delete().catchError((_) => File(staged)));
    }
  }

  static Future<void> _collect(SafDocumentFile dir, String rel, List<_Found> out) async {
    final children = await _saf.list(dir.uri);
    for (final c in children) {
      final childRel = rel.isEmpty ? c.name : p.join(rel, c.name);
      if (c.isDir) {
        await _collect(c, childRel, out);
      } else {
        out.add(_Found(c, childRel));
      }
    }
  }
}
