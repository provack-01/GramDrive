import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'drive_state.dart';

/// Files kept on this device so they open without the internet.
///
/// The parts are stored exactly as they are in Telegram: an encrypted file
/// stays encrypted on disk and is only opened with your passphrase, like
/// everything else. Which files are kept is a choice for each device, so it
/// is not shared with the other devices.
class OfflineStore {
  OfflineStore(this.dir);
  final Directory dir;

  /// Files chosen one by one, and folders (with everything inside them,
  /// including files added later).
  final files = <String>{};
  final folders = <String>{};

  /// Files whose every part is on this device now, with the size on disk.
  final complete = <String, int>{};

  File get _manifest => File(p.join(dir.path, 'offline.json'));

  File partFile(String entryId, int part) => File(p.join(dir.path, '$entryId.$part'));

  Future<void> load() async {
    files.clear();
    folders.clear();
    complete.clear();
    try {
      if (!await _manifest.exists()) return;
      final j = jsonDecode(await _manifest.readAsString()) as Map<String, dynamic>;
      files.addAll(((j['files'] as List?) ?? []).cast<String>());
      folders.addAll(((j['folders'] as List?) ?? []).cast<String>());
      (j['complete'] as Map? ?? {}).forEach((k, v) => complete['$k'] = (v as num).toInt());
    } catch (_) {
      // A damaged list starts empty; files left on disk are cleaned up later.
    }
  }

  Future<void> save() async {
    await dir.create(recursive: true);
    final tmp = File('${_manifest.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'files': files.toList(),
      'folders': folders.toList(),
      'complete': complete,
    }));
    await tmp.rename(_manifest.path);
  }

  bool isComplete(String id) => complete.containsKey(id);

  /// The file is on this device, or in a folder that is kept.
  bool isWanted(DriveEntry e) =>
      files.contains(e.id) || folders.any((f) => inFolder(e.folder, f));

  static bool inFolder(String entryFolder, String folder) {
    final a = entryFolder.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).join('/');
    final b = folder.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).join('/');
    if (b.isEmpty) return true;
    return a == b || a.startsWith('$b/');
  }

  /// A part that can be read from here, or null.
  File? readablePart(DriveEntry e, int part) {
    if (!complete.containsKey(e.id)) return null;
    final f = partFile(e.id, part);
    return f.existsSync() ? f : null;
  }

  int get usedBytes => complete.values.fold(0, (a, b) => a + b);

  Future<void> markComplete(DriveEntry e) async {
    var bytes = 0;
    for (var i = 0; i < e.parts; i++) {
      final f = partFile(e.id, i);
      if (await f.exists()) bytes += await f.length();
    }
    complete[e.id] = bytes;
    await save();
  }

  Future<void> remove(Iterable<String> ids) async {
    for (final id in ids.toSet()) {
      files.remove(id);
      complete.remove(id);
      await _deleteParts(id);
    }
    await save();
  }

  Future<void> _deleteParts(String id) async {
    if (!await dir.exists()) return;
    await for (final f in dir.list()) {
      final name = p.basename(f.path);
      if (f is File && name.startsWith('$id.') && !name.endsWith('.json')) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> removeAll() async {
    files.clear();
    folders.clear();
    complete.clear();
    if (await dir.exists()) {
      await for (final f in dir.list()) {
        if (f is File && !f.path.endsWith('offline.json')) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    }
    await save();
  }

  /// Deletes copies of files that are gone from the drive, and half-copied
  /// files that were never finished.
  Future<int> cleanUp(Set<String> existingIds) async {
    var removed = 0;
    for (final id in complete.keys.toList()) {
      if (!existingIds.contains(id)) {
        complete.remove(id);
        files.remove(id);
        await _deleteParts(id);
        removed++;
      }
    }
    if (await dir.exists()) {
      await for (final f in dir.list()) {
        if (f is! File) continue;
        final name = p.basename(f.path);
        if (name == 'offline.json') continue;
        final id = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
        if (!complete.containsKey(id)) {
          try {
            await f.delete();
            removed++;
          } catch (_) {}
        }
      }
    }
    if (removed > 0) await save();
    return removed;
  }
}
