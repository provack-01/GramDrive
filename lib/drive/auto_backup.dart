import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'drive_controller.dart';

/// A folder that is backed up by itself.
class WatchedFolder {
  WatchedFolder({
    required this.path,
    required this.name,
    this.encrypt = false,
    this.enabled = true,
  });

  final String path;

  /// Files go to the "Auto-backup" folder, under this name, in the drive.
  final String name;
  bool encrypt;
  bool enabled;
  String status = '';

  Map<String, dynamic> toJson() =>
      {'path': path, 'name': name, 'encrypt': encrypt, 'enabled': enabled};

  factory WatchedFolder.fromJson(Map<String, dynamic> j) => WatchedFolder(
        path: j['path'] as String,
        name: j['name'] as String,
        encrypt: j['encrypt'] as bool? ?? false,
        enabled: j['enabled'] as bool? ?? true,
      );
}

/// Looks at the chosen folders every few minutes and queues what is new or
/// changed. The upload queue does the rest, with the same daily limits,
/// pacing, encryption and mirroring as everything else.
class AutoBackup extends ChangeNotifier {
  AutoBackup(this.drive);

  final DriveController drive;
  final List<WatchedFolder> watches = [];
  final Map<String, String> _seen = {};
  Timer? _timer;
  bool scanning = false;
  String status = '';

  /// A file must be this old (since its last change) before it is taken, so
  /// half-written files and downloads in progress are left alone.
  static const settle = Duration(seconds: 90);

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'autobackup.json'));
  }

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      watches
        ..clear()
        ..addAll([
          for (final w in (j['watches'] as List? ?? []))
            WatchedFolder.fromJson((w as Map).cast<String, dynamic>()),
        ]);
      _seen
        ..clear()
        ..addAll((j['seen'] as Map? ?? {}).map((k, v) => MapEntry('$k', '$v')));
    } catch (_) {
      // Start fresh if the file is damaged.
    }
    notifyListeners();
  }

  Future<void> _save() async {
    final f = await _file();
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'watches': [for (final w in watches) w.toJson()],
      'seen': _seen,
    }));
    await tmp.rename(f.path);
  }

  /// Starts the regular check. The first one comes shortly after start-up.
  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 3), (_) => scanNow());
    Timer(const Duration(seconds: 20), scanNow);
  }

  void stop() => _timer?.cancel();

  static bool _skip(String path) {
    final name = p.basename(path);
    final lower = name.toLowerCase();
    if (name.startsWith('.') || name.startsWith('~\$')) return true;
    if (path.contains('${Platform.pathSeparator}.thumbnails')) return true;
    return const [
          '.tmp', '.part', '.partial', '.crdownload', '.swp', '.lock', '.temp',
        ].any(lower.endsWith) ||
        lower == 'thumbs.db' ||
        lower == 'desktop.ini';
  }

  /// [includeExisting] false marks what is there now as already backed up, so
  /// only new files are taken.
  Future<void> add(
    String path, {
    String? name,
    bool encrypt = false,
    bool includeExisting = true,
  }) async {
    if (watches.any((w) => p.equals(w.path, path))) return;
    final w = WatchedFolder(
      path: path,
      name: name ?? p.basename(path),
      encrypt: encrypt,
    );
    watches.add(w);
    if (!includeExisting) {
      await for (final e in Directory(path).list(recursive: true, followLinks: false)) {
        if (e is File && !_skip(e.path)) {
          final s = await e.stat();
          _seen[e.path] = '${s.size}:${s.modified.millisecondsSinceEpoch}';
        }
      }
    }
    await _save();
    notifyListeners();
    unawaited(scanNow());
  }

  Future<void> remove(WatchedFolder w) async {
    watches.remove(w);
    await _save();
    notifyListeners();
  }

  Future<void> update(WatchedFolder w, {bool? enabled, bool? encrypt}) async {
    if (enabled != null) w.enabled = enabled;
    if (encrypt != null) w.encrypt = encrypt;
    await _save();
    notifyListeners();
    if (enabled == true) unawaited(scanNow());
  }

  /// Checks every folder now. Returns how many files were queued.
  Future<int> scanNow() async {
    if (scanning) return 0;
    if (!drive.isSetUp) {
      status = 'Waiting for the drive to be ready';
      notifyListeners();
      return 0;
    }
    scanning = true;
    var queued = 0;
    final items = <UploadItem>[];
    try {
      for (final w in watches.where((w) => w.enabled)) {
        final dir = Directory(w.path);
        if (!await dir.exists()) {
          // Never treated as "everything was deleted": nothing is removed.
          w.status = 'Folder not found. Nothing was changed.';
          continue;
        }
        if (w.encrypt && drive.crypto == null) {
          w.status = 'Unlock encryption to back this folder up';
          continue;
        }
        var waiting = 0;
        var found = 0;
        await for (final e in dir.list(recursive: true, followLinks: false)) {
          if (e is! File || _skip(e.path)) continue;
          final FileStat s;
          try {
            s = await e.stat();
          } on FileSystemException {
            continue;
          }
          if (s.size == 0) continue;
          if (DateTime.now().difference(s.modified) < settle) {
            waiting++;
            continue;
          }
          final signature = '${s.size}:${s.modified.millisecondsSinceEpoch}';
          if (_seen[e.path] == signature) continue;
          _seen[e.path] = signature;
          final relative = p.relative(p.dirname(e.path), from: w.path);
          items.add(UploadItem(
            path: e.path,
            name: p.basename(e.path),
            folder: DriveController.cleanPath(
              'Auto-backup/${w.name}/${relative == '.' ? '' : relative.replaceAll('\\', '/')}',
            ),
            size: s.size,
            encrypt: w.encrypt && drive.crypto != null,
          ));
          found++;
        }
        queued += found;
        w.status = found > 0
            ? '$found new file${found == 1 ? '' : 's'} queued'
            : waiting > 0
                ? '$waiting still being written'
                : 'Up to date';
      }
      if (items.isNotEmpty) {
        drive.enqueueItems(items);
        await _save();
      }
      status = queued > 0 ? '$queued file${queued == 1 ? '' : 's'} queued' : 'Up to date';
    } finally {
      scanning = false;
      notifyListeners();
    }
    return queued;
  }
}
