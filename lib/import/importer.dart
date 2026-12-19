import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../drive/drive_controller.dart';
import 'exif_date.dart';
import 'rclone_tool.dart';
import 'sources.dart';
import 'takeout.dart';

enum ImportKind { takeout, folder, cloud }

enum ImportStage { idle, scanning, ready, running, paused, finished }

/// Brings files in from outside: a Google Photos export (folders or ZIPs), or
/// any folder such as the OneDrive folder on this computer.
///
/// It feeds the normal upload queue a little at a time, so your own upload
/// rules, daily limit and pacing apply, and a huge export never fills the
/// disk. What is already stored is remembered, so it can stop and carry on
/// (even after a restart) without doing anything twice.
class ImportJob extends ChangeNotifier {
  ImportJob(this.drive);

  final DriveController drive;

  ImportStage stage = ImportStage.idle;
  String message = '';
  ImportKind kind = ImportKind.takeout;
  List<String> inputs = [];
  String root = 'Google Photos';
  bool byMonth = true;
  bool keepAlbums = true;
  bool keepStars = true;

  ImportPlan? plan;
  ImportSource? _source;

  /// Reads OneDrive (through rclone) for cloud imports.
  RcloneTool? cloud;

  /// Plan positions that are stored.
  final _done = <int>{};
  int stored = 0;
  int failed = 0;
  bool _stop = false;
  bool _cancel = false;
  Timer? _saveTimer;

  /// Keep at most this much waiting to be uploaded.
  static const _maxWaiting = 30;
  static const _maxWaitingBytes = 2 * 1024 * 1024 * 1024;

  int get total => plan?.files.length ?? 0;
  int get remaining => total - _done.length;
  bool get busy => stage == ImportStage.scanning || stage == ImportStage.running;

  // ---- Remembering ----------------------------------------------------------

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'import_job.json'));
  }

  Future<Directory> _staging() async {
    final dir = await getApplicationSupportDirectory();
    return Directory(p.join(dir.path, 'import_staging'))..createSync(recursive: true);
  }

  /// Files already stored are remembered by name, so a restart can skip them.
  final _doneKeys = <String>{};

  static String _key(PlannedFile f) => '${f.source}|${f.size}';

  Future<void> _save() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode({
        'kind': kind.name,
        'inputs': inputs,
        'root': root,
        'byMonth': byMonth,
        'keepAlbums': keepAlbums,
        'keepStars': keepStars,
        'done': _doneKeys.toList(),
        'finished': stage == ImportStage.finished,
      }));
    } catch (_) {}
  }

  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 3), _save);
  }

  /// An import that was left half done, if any.
  Future<bool> hasUnfinished() async {
    try {
      final f = await _file();
      if (!await f.exists()) return false;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return j['finished'] != true && (j['inputs'] as List?)?.isNotEmpty == true;
    } catch (_) {
      return false;
    }
  }

  /// Picks an unfinished import up again: it looks at the files once more
  /// and skips what is stored.
  /// The tool that reads OneDrive. Its private sign-in file lives next to
  /// the app's other data.
  Future<RcloneTool> cloudTool() async {
    if (cloud != null) return cloud!;
    final dir = await getApplicationSupportDirectory();
    return cloud = RcloneTool(configFile: RcloneTool.configIn(dir.path));
  }

  Future<void> resumeSaved() async {
    final f = await _file();
    final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    kind = ImportKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => ImportKind.takeout);
    inputs = ((j['inputs'] as List?) ?? []).cast<String>();
    root = j['root'] as String? ?? root;
    byMonth = j['byMonth'] as bool? ?? true;
    keepAlbums = j['keepAlbums'] as bool? ?? true;
    keepStars = j['keepStars'] as bool? ?? true;
    _doneKeys
      ..clear()
      ..addAll(((j['done'] as List?) ?? []).cast<String>());
    if (kind == ImportKind.cloud) {
      final tool = await cloudTool();
      if (!tool.signedIn) {
        message = 'Sign in to OneDrive again to continue this import.';
        stage = ImportStage.idle;
        notifyListeners();
        return;
      }
    }
    await scan(kind: kind, paths: inputs, keepDone: true);
  }

  // ---- Looking ----------------------------------------------------------------

  /// Reads what is in [paths] (folders, or ZIP files) and works out the plan.
  /// Nothing is uploaded yet.
  Future<void> scan({
    required ImportKind kind,
    required List<String> paths,
    bool keepDone = false,
  }) async {
    if (busy) return;
    stage = ImportStage.scanning;
    message = 'Looking at the files…';
    this.kind = kind;
    inputs = paths;
    plan = null;
    stored = 0;
    failed = 0;
    _done.clear();
    if (!keepDone) _doneKeys.clear();
    notifyListeners();
    try {
      await _source?.close();
      final parts = <ImportSource>[
        if (kind == ImportKind.cloud)
          RcloneSource(cloud!, paths)
        else
          for (final path in paths)
            if (path.toLowerCase().endsWith('.zip')) ZipSource(path) else FolderSource(path),
      ];
      final source = CombinedSource(parts, name: kind == ImportKind.cloud ? 'OneDrive' : null);
      _source = source;
      final files = await source.list();
      if (files.isEmpty) {
        stage = ImportStage.idle;
        message = 'No files were found there.';
        notifyListeners();
        return;
      }
      final isTakeout = kind == ImportKind.takeout && looksLikeTakeout(files);
      if (isTakeout) {
        message = 'Reading the dates and albums…';
        notifyListeners();
        final infos = await _readSidecars(source, files);
        plan = planTakeout(files, infos, root: root, byMonth: byMonth);
      } else {
        if (kind == ImportKind.takeout) {
          message = 'This does not look like a Google Photos export, so it is '
              'imported as a plain folder.';
        }
        plan = planFolder(files, root: root);
      }
      _applyOptions();
      // What an earlier run already stored.
      for (var i = 0; i < plan!.files.length; i++) {
        if (_doneKeys.contains(_key(plan!.files[i]))) _done.add(i);
      }
      stored = _done.length;
      stage = ImportStage.ready;
      notifyListeners();
    } catch (e) {
      stage = ImportStage.idle;
      message = 'Could not read that: $e';
      notifyListeners();
    }
  }

  void _applyOptions() {
    final pl = plan;
    if (pl == null) return;
    if (!keepAlbums) {
      for (final f in pl.files) {
        f.albums.clear();
      }
    }
  }

  Future<Map<String, SidecarInfo>> _readSidecars(ImportSource source, List<ExportFile> files) =>
      readSidecars(source, files, onProgress: (n) {
        message = 'Reading the dates and albums… $n';
        notifyListeners();
      });

  // ---- Running ----------------------------------------------------------------

  /// Back to the start screen after a finished import.
  void reset() {
    plan = null;
    stage = ImportStage.idle;
    message = '';
    notifyListeners();
  }

  void pause() {
    _stop = true;
    notifyListeners();
  }

  Future<void> cancel() async {
    _cancel = true;
    _stop = true;
    // What was handed to the queue but not sent yet is taken back.
    for (final i in drive.queue.toList()) {
      if ((i.tag?.startsWith('import:') ?? false) && i.status != ItemStatus.done) {
        drive.cancelItem(i);
      }
    }
    if (stage != ImportStage.running) {
      await _finishUp(reset: true);
    }
  }

  Future<void> _finishUp({bool reset = false}) async {
    await _source?.close();
    _source = null;
    // The OneDrive sign-in is only kept while it is needed.
    if (kind == ImportKind.cloud) await cloud?.signOut();
    final dir = await _staging();
    if (await dir.exists() && !drive.queue.any((i) => i.staged && i.status != ItemStatus.done)) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
    if (reset) {
      plan = null;
      stage = ImportStage.idle;
      message = 'Import cancelled. What was already stored stays in your drive.';
      _done.clear();
      _doneKeys.clear();
      try {
        final f = await _file();
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    notifyListeners();
  }

  int _waitingCount() => drive.queue
      .where((i) =>
          (i.tag?.startsWith('import:') ?? false) &&
          i.status != ItemStatus.done &&
          i.status != ItemStatus.failed &&
          !i.cancelled)
      .length;

  int _waitingBytes() => drive.queue
      .where((i) =>
          (i.tag?.startsWith('import:') ?? false) &&
          i.status != ItemStatus.done &&
          i.status != ItemStatus.failed &&
          !i.cancelled)
      .fold(0, (a, i) => a + i.size);

  /// Starts (or continues) feeding the plan to the upload queue.
  Future<void> start() async {
    final pl = plan;
    if (pl == null || stage == ImportStage.running) return;
    if (!drive.isSetUp) {
      message = 'Set up the drive first.';
      notifyListeners();
      return;
    }
    stage = ImportStage.running;
    _stop = false;
    _cancel = false;
    message = '';
    final prior = drive.onItemStored;
    drive.onItemStored = (item) {
      prior?.call(item);
      _onStored(item);
    };
    await _save();
    notifyListeners();
    final staging = await _staging();
    final taken = <String>{
      for (final e in drive.state.entries) '${DriveController.cleanPath(e.folder)}/${e.name}',
      for (final i in drive.queue) '${DriveController.cleanPath(i.folder)}/${i.name}',
    };
    final inQueue = {
      for (final i in drive.queue)
        if ((i.tag?.startsWith('import:') ?? false) && i.status != ItemStatus.done && !i.cancelled)
          i.tag!,
    };
    try {
      for (var idx = 0; idx < pl.files.length && !_stop; idx++) {
        if (_done.contains(idx) || inQueue.contains('import:$idx')) continue;
        final f = pl.files[idx];
        // Wait while enough is already queued.
        while (!_stop &&
            (_waitingCount() >= _maxWaiting || _waitingBytes() >= _maxWaitingBytes)) {
          message = drive.holdReason.isNotEmpty
              ? 'Waiting: ${drive.holdReason}'
              : 'Uploading what is queued…';
          notifyListeners();
          await Future<void>.delayed(const Duration(seconds: 3));
        }
        if (_stop) break;
        if (drive.hasEncryption && drive.crypto == null && drive.encryptNew) {
          message = 'Unlock encryption to continue the import.';
          _stop = true;
          break;
        }
        message = '';
        final local = _source!.localFile(f.source);
        File file;
        var staged = false;
        try {
          if (local != null && await local.exists()) {
            file = local;
          } else {
            file = File(p.join(staging.path, '$idx${p.extension(f.name)}'));
            await _source!.extractTo(f.source, file);
            staged = true;
          }
        } catch (e) {
          failed++;
          message = 'Could not read ${f.name}: $e';
          notifyListeners();
          continue;
        }
        // A picture's own date beats the file's change date.
        var takenAt = f.takenAt;
        if (f.guessedDate) {
          final exif = await exifTakenAt(file);
          if (exif != null) takenAt = exif;
        }
        final folder = DriveController.cleanPath(f.folder);
        var name = f.name;
        var n = 1;
        while (taken.contains('$folder/$name')) {
          n++;
          name = '${p.basenameWithoutExtension(f.name)} ($n)${p.extension(f.name)}';
        }
        taken.add('$folder/$name');
        drive.enqueueItems([
          UploadItem(
            path: file.path,
            name: name,
            folder: folder,
            size: f.size,
            encrypt: drive.encryptNew && drive.crypto != null,
            staged: staged,
            takenAt: takenAt?.toUtc().toIso8601String(),
            tag: 'import:$idx',
            separate: true,
          ),
        ]);
        notifyListeners();
      }
      // Everything is queued; wait for the last uploads to finish.
      while (!_stop && _waitingCount() > 0) {
        message = drive.holdReason.isNotEmpty ? 'Waiting: ${drive.holdReason}' : 'Finishing the uploads…';
        notifyListeners();
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    } finally {
      drive.onItemStored = prior;
    }
    if (_cancel) {
      await _finishUp(reset: true);
      return;
    }
    if (_stop) {
      stage = ImportStage.paused;
      if (message.isEmpty) message = 'Paused. Press Continue to carry on.';
    } else {
      stage = ImportStage.finished;
      message = 'Import finished.';
      await _finishUp();
    }
    await _save();
    notifyListeners();
  }

  void _onStored(UploadItem item) {
    final tag = item.tag;
    final pl = plan;
    if (tag == null || !tag.startsWith('import:') || pl == null) return;
    final idx = int.tryParse(tag.substring(7));
    if (idx == null || idx >= pl.files.length) return;
    final f = pl.files[idx];
    if (_done.add(idx)) stored++;
    _doneKeys.add(_key(f));
    final id = item.entryId;
    if (id != null && ((keepStars && f.favorite) || f.archived || f.albums.isNotEmpty)) {
      unawaited(drive.applyImportedMeta(
        id,
        favorite: keepStars && f.favorite,
        archived: f.archived,
        albums: f.albums,
      ));
    }
    _saveSoon();
    notifyListeners();
  }

  /// How many items of this import ended in a failure in the queue.
  int get failedInQueue => drive.queue
      .where((i) => (i.tag?.startsWith('import:') ?? false) && i.status == ItemStatus.failed)
      .length;
}

/// Finds and reads the JSON file of every picture. Keyed by the picture's path.
Future<Map<String, SidecarInfo>> readSidecars(
  ImportSource source,
  List<ExportFile> files, {
  void Function(int done)? onProgress,
}) async {
  final byDir = <String, List<ExportFile>>{};
  for (final f in files) {
    (byDir[f.dir] ??= []).add(f);
  }
  final infos = <String, SidecarInfo>{};
  var n = 0;
  for (final MapEntry(key: dir, value: list) in byDir.entries) {
    final index = SidecarIndex([
      for (final f in list)
        if (isSidecarName(f.name)) f.name,
    ]);
    for (final f in list) {
      if (isIgnoredName(f.name)) continue;
      final json = index.find(f.name);
      if (json == null) continue;
      final text = await source.readText(dir.isEmpty ? json : '$dir/$json');
      final info = text == null ? null : parseSidecar(text);
      if (info != null) infos[f.path] = info;
      if (++n % 500 == 0) {
        onProgress?.call(n);
        await Future<void>.delayed(Duration.zero);
      }
    }
  }
  return infos;
}
