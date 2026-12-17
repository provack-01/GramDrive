import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../drive/drive_controller.dart';
import '../drive/drive_state.dart';
import '../platform/notifier.dart';
import 'export_plan.dart';

enum ExportStage { idle, ready, running, paused, finished }

/// Saves a full, readable copy of the drive on a disk of your own, so a copy
/// exists outside Telegram. Safe to run again later: files already saved are
/// skipped, so it only brings the copy up to date.
class ExportJob extends ChangeNotifier {
  ExportJob(this.drive, {Future<void> Function(DriveEntry e, File target)? saver})
      : _saver = saver;

  final DriveController drive;
  final Future<void> Function(DriveEntry e, File target)? _saver;

  ExportStage stage = ExportStage.idle;
  String dest = '';
  String folder = '';
  String message = '';
  List<ExportItem> plan = [];

  int saved = 0;
  int alreadyThere = 0;
  int lockedSkipped = 0;
  int bytesDone = 0;
  final failures = <String>[];
  String current = '';
  int? freeBytes;
  bool _stop = false;

  static const stateName = '.gramdrive-export.json';

  int get total => plan.length;
  int get totalBytes => plan.fold(0, (a, i) => a + i.entry.size);
  int get encryptedCount => plan.where((i) => i.entry.encrypted).length;
  bool get locked => encryptedCount > 0 && drive.crypto == null;
  bool get busy => stage == ExportStage.running;

  /// Works out what would be saved. Nothing is written yet.
  void prepare({String folder = ''}) {
    this.folder = folder;
    plan = planExport(drive.state.entries, folder: folder);
    saved = 0;
    alreadyThere = 0;
    lockedSkipped = 0;
    bytesDone = 0;
    failures.clear();
    message = '';
    stage = dest.isEmpty ? ExportStage.idle : ExportStage.ready;
    notifyListeners();
  }

  Future<void> chooseDestination(String path) async {
    dest = path;
    freeBytes = await freeSpaceOf(path);
    stage = plan.isEmpty ? ExportStage.idle : ExportStage.ready;
    notifyListeners();
  }

  /// Free space on the disk holding [path], or null if it cannot be told.
  static Future<int?> freeSpaceOf(String path) async {
    try {
      if (Platform.isWindows) {
        final letter = path.length >= 2 && path[1] == ':' ? path[0] : null;
        if (letter == null) return null;
        final r = await Process.run('powershell', [
          '-NoProfile',
          '-Command',
          '(Get-PSDrive -Name $letter).Free',
        ]);
        return int.tryParse('${r.stdout}'.trim());
      }
      final r = await Process.run('df', ['-k', path]);
      final lines = '${r.stdout}'.trim().split('\n');
      if (lines.length < 2) return null;
      final cols = lines.last.trim().split(RegExp(r'\s+'));
      final kb = int.tryParse(cols.length > 3 ? cols[3] : '');
      return kb == null ? null : kb * 1024;
    } catch (_) {
      return null;
    }
  }

  bool get notEnoughRoom => freeBytes != null && freeBytes! < totalBytes + 512 * 1024 * 1024;

  void pause() {
    _stop = true;
    notifyListeners();
  }

  // ---- Saving -----------------------------------------------------------------

  Map<String, dynamic> _readState() {
    try {
      final f = File(p.join(dest, stateName));
      if (f.existsSync()) return (jsonDecode(f.readAsStringSync()) as Map).cast<String, dynamic>();
    } catch (_) {}
    return {};
  }

  void _writeState(Map<String, String> done) {
    try {
      File(p.join(dest, stateName)).writeAsStringSync(jsonEncode({'done': done}));
    } catch (_) {}
  }

  /// A path short enough for Windows (260 characters), or a flat one.
  String _fit(ExportItem item) {
    final full = p.join(dest, p.joinAll(item.relPath.split('/')));
    if (!Platform.isWindows || full.length <= 240) return item.relPath;
    final name = safeSegment(item.entry.name, max: 60);
    return '_long paths/${item.entry.id}_$name';
  }

  static bool _diskFull(Object e) {
    if (e is FileSystemException) {
      final code = e.osError?.errorCode;
      return code == 112 || code == 39 || code == 28;
    }
    return false;
  }

  Future<void> start() async {
    if (stage == ExportStage.running || plan.isEmpty || dest.isEmpty) return;
    stage = ExportStage.running;
    _stop = false;
    message = '';
    saved = 0;
    alreadyThere = 0;
    lockedSkipped = 0;
    bytesDone = 0;
    failures.clear();
    notifyListeners();
    try {
      await Directory(dest).create(recursive: true);
    } catch (e) {
      stage = ExportStage.idle;
      message = 'Cannot write to that folder: $e';
      notifyListeners();
      return;
    }
    final done = {
      for (final e in ((_readState()['done'] as Map?) ?? {}).entries) '${e.key}': '${e.value}',
    };
    final shownPath = <String, String>{};
    var sinceSave = 0;
    for (final item in plan) {
      if (_stop) break;
      final e = item.entry;
      final rel = _fit(item);
      shownPath[e.id] = rel;
      final target = File(p.join(dest, p.joinAll(rel.split('/'))));
      current = e.name;
      if (done[e.id] == rel && await target.exists() && await target.length() == e.size) {
        alreadyThere++;
        bytesDone += e.size;
        continue;
      }
      if (e.encrypted && drive.crypto == null) {
        lockedSkipped++;
        continue;
      }
      final part = File('${target.path}.gdpart');
      try {
        await target.parent.create(recursive: true);
        await (_saver ?? drive.exportEntryTo)(e, part);
        if (await target.exists()) await target.delete();
        await part.rename(target.path);
        final when = DateTime.tryParse(e.shownAt);
        if (when != null) {
          try {
            await target.setLastModified(when);
          } catch (_) {}
        }
        done[e.id] = rel;
        saved++;
        bytesDone += e.size;
        if (++sinceSave >= 25) {
          sinceSave = 0;
          _writeState(done);
        }
      } catch (err) {
        try {
          if (await part.exists()) await part.delete();
        } catch (_) {}
        if (_diskFull(err)) {
          message = 'The disk is full. Free some space, then press Continue.';
          _stop = true;
        } else {
          failures.add('${e.name}: $err');
        }
      }
      notifyListeners();
      // A short rest between files keeps Telegram relaxed.
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _writeState(done);
    final finishedAll = !_stop;
    // The list files describe what is on the disk now.
    final present = [
      for (final item in plan)
        if (done.containsKey(item.entry.id))
          ExportItem(item.entry, shownPath[item.entry.id] ?? item.relPath),
    ];
    try {
      File(p.join(dest, 'manifest.csv')).writeAsStringSync(manifestCsv(present));
      File(p.join(dest, 'SHA256SUMS.txt')).writeAsStringSync(sha256Sums(present));
      File(p.join(dest, 'README.txt')).writeAsStringSync(
        'This is an offline copy of a GramDrive drive.\r\n'
        'Saved: ${DateTime.now().toIso8601String()}\r\n\r\n'
        'The files are in their normal folders. manifest.csv lists every file '
        'with its size, date, stars and albums. SHA256SUMS.txt lets you check '
        'every file with a standard tool (for example: sha256sum -c SHA256SUMS.txt).\r\n'
        'Encrypted files in the drive are saved readable here: keep this disk safe '
        '(for example with BitLocker or FileVault).\r\n',
      );
    } catch (_) {}
    current = '';
    if (finishedAll) {
      stage = ExportStage.finished;
      message = lockedSkipped > 0
          ? '$lockedSkipped encrypted files were skipped. Unlock encryption and run it again.'
          : failures.isEmpty
              ? 'Your offline copy is complete.'
              : '${failures.length} files could not be saved. Run it again to retry them.';
      if (drive.state.ui['notify'] != 'false') {
        Notifier.show('Offline copy finished', '$saved files saved to $dest.', id: 22);
      }
    } else {
      stage = ExportStage.paused;
      if (message.isEmpty) message = 'Paused. Press Continue to carry on.';
    }
    notifyListeners();
  }

  void reset() {
    stage = ExportStage.idle;
    message = '';
    plan = [];
    notifyListeners();
  }
}
