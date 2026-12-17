import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

import 'drive_controller.dart';
import 'drive_state.dart';
import 'phone_plan.dart';

class DeviceAlbum {
  DeviceAlbum(this.id, this.name, this.count);
  final String id;
  final String name;
  final int count;
}

/// One picture the phone could safely give up, with its size.
class FreeUpItem {
  FreeUpItem(this.assetId, this.name, this.size);
  final String assetId;
  final String name;
  final int size;
}

class FreeUpPlan {
  final ok = <FreeUpItem>[];
  final skipped = <FreeUpBlock, int>{};
  int get bytes => ok.fold(0, (a, b) => a + b.size);
}

/// Backs up the phone's pictures and videos by themselves.
///
/// It looks at the chosen device albums every few minutes, queues what is
/// new, and remembers each picture it stored (with its size and change
/// time). Pictures are never removed from the phone unless the owner asks,
/// and then only after Telegram itself confirms every copy.
class PhoneBackup extends ChangeNotifier {
  PhoneBackup(this.drive);

  final DriveController drive;

  static bool get supported => Platform.isAndroid;

  bool enabled = false;
  bool includeVideos = true;
  bool byMonth = true;

  /// Pictures newer than this stay on the phone when freeing space.
  int keepDays = 30;
  final Set<String> albumIds = {};
  final Map<String, String> albumNames = {};
  final Map<String, BackedUpAsset> done = {};

  String status = '';
  bool scanning = false;
  bool hasAccess = false;
  int onPhone = 0;
  int waiting = 0;

  Timer? _timer;
  DateTime _lastScan = DateTime.fromMillisecondsSinceEpoch(0);

  /// At most this many pictures wait in the queue at once, so a huge gallery
  /// does not fill the list on the first day.
  static const _backlog = 300;

  int get backedUp => done.length;

  // ---- Saving ---------------------------------------------------------------

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'phone_backup.json'));
  }

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      enabled = j['enabled'] as bool? ?? false;
      includeVideos = j['includeVideos'] as bool? ?? true;
      byMonth = j['byMonth'] as bool? ?? true;
      keepDays = (j['keepDays'] as num?)?.toInt() ?? 30;
      albumIds
        ..clear()
        ..addAll(((j['albums'] as List?) ?? []).cast<String>());
      albumNames
        ..clear()
        ..addAll(((j['albumNames'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v')));
      done.clear();
      (j['done'] as Map? ?? {}).forEach((k, v) {
        try {
          done['$k'] = BackedUpAsset.fromJson((v as Map).cast<String, dynamic>());
        } catch (_) {}
      });
    } catch (_) {
      // A damaged file starts the list again; the drive itself is untouched.
    }
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final f = await _file();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode({
        'enabled': enabled,
        'includeVideos': includeVideos,
        'byMonth': byMonth,
        'keepDays': keepDays,
        'albums': albumIds.toList(),
        'albumNames': albumNames,
        'done': done.map((k, v) => MapEntry(k, v.toJson())),
      }));
      await tmp.rename(f.path);
    } catch (_) {}
  }

  Future<void> changed() async {
    await _save();
    notifyListeners();
  }

  // ---- Running --------------------------------------------------------------

  void start() {
    if (!supported) return;
    final previous = drive.onItemStored;
    drive.onItemStored = (item) {
      previous?.call(item);
      _stored(item);
    };
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => scan());
    Timer(const Duration(seconds: 30), scan);
  }

  void stop() => _timer?.cancel();

  Future<bool> requestAccess() async {
    if (!supported) return false;
    final state = await PhotoManager.requestPermissionExtend();
    hasAccess = state.hasAccess;
    notifyListeners();
    return hasAccess;
  }

  Future<List<DeviceAlbum>> listAlbums() async {
    if (!await requestAccess()) return [];
    final paths = await PhotoManager.getAssetPathList(
      hasAll: false,
      type: includeVideos ? RequestType.common : RequestType.image,
    );
    final out = <DeviceAlbum>[];
    for (final path in paths) {
      final n = await path.assetCountAsync;
      if (n > 0) out.add(DeviceAlbum(path.id, path.name, n));
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  /// A picture is stored in the drive: remember it.
  void _stored(UploadItem item) {
    final tag = item.tag;
    if (tag == null || !tag.startsWith('phone:') || item.entryId == null) return;
    final parts = tag.substring(6).split('|');
    if (parts.length < 4) return;
    done[parts[0]] = BackedUpAsset(
      entryId: item.entryId!,
      size: int.tryParse(parts[1]) ?? item.size,
      modifiedMs: int.tryParse(parts[2]) ?? 0,
      createdMs: int.tryParse(parts[3]) ?? 0,
      at: DateTime.now().toUtc().toIso8601String(),
    );
    unawaited(_save());
    notifyListeners();
  }

  Set<String> _queuedAssets() => {
        for (final i in drive.queue)
          if (!i.cancelled &&
              i.status != ItemStatus.done &&
              (i.tag?.startsWith('phone:') ?? false))
            i.tag!.substring(6).split('|').first,
      };

  /// Looks for pictures that are not backed up yet and queues them.
  Future<int> scan({bool force = false}) async {
    if (!supported || scanning) return 0;
    if (!enabled && !force) return 0;
    if (!drive.isSetUp) {
      status = 'Waiting for the drive to be ready';
      notifyListeners();
      return 0;
    }
    if (DateTime.now().difference(_lastScan) < const Duration(minutes: 1) && !force) {
      return 0;
    }
    scanning = true;
    notifyListeners();
    var queued = 0;
    try {
      if (!await requestAccess()) {
        status = 'Allow GramDrive to see your photos to back them up';
        return 0;
      }
      if (albumIds.isEmpty) {
        status = 'Choose which albums to back up';
        return 0;
      }
      if (drive.state.keyBundle != null && drive.crypto == null && drive.encryptNew) {
        status = 'Unlock encryption to back up';
        return 0;
      }
      final inQueue = _queuedAssets();
      final backlog = drive.queue
          .where((i) => !i.cancelled && i.status != ItemStatus.done)
          .length;
      var room = _backlog - backlog;
      final taken = <String>{
        for (final i in drive.queue)
          if (!i.cancelled && i.status != ItemStatus.done)
            '${DriveController.cleanPath(i.folder)}/${i.name}',
      };
      final paths = await PhotoManager.getAssetPathList(
        hasAll: false,
        type: includeVideos ? RequestType.common : RequestType.image,
        filterOption: FilterOptionGroup(
          orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
      var total = 0;
      var missing = 0;
      final items = <UploadItem>[];
      for (final path in paths.where((x) => albumIds.contains(x.id))) {
        final count = await path.assetCountAsync;
        total += count;
        for (var page = 0; page * 100 < count; page++) {
          final assets = await path.getAssetListPaged(page: page, size: 100);
          for (final a in assets) {
            if (done.containsKey(a.id) || inQueue.contains(a.id)) continue;
            missing++;
            if (room <= 0) continue;
            final item = await _itemFor(a, path.name, taken);
            if (item == null) continue;
            items.add(item);
            room--;
          }
          // The rest is only counted, so a huge gallery stays quick.
        }
      }
      onPhone = total;
      waiting = missing;
      if (items.isNotEmpty) {
        drive.enqueueItems(items);
        queued = items.length;
      }
      status = missing == 0
          ? 'Everything on this phone is backed up'
          : '$missing not backed up yet';
    } catch (e) {
      status = 'Could not read the photos: $e';
    } finally {
      scanning = false;
      _lastScan = DateTime.now();
      notifyListeners();
    }
    return queued;
  }

  Future<UploadItem?> _itemFor(AssetEntity a, String album, Set<String> taken) async {
    final File? file;
    try {
      file = await a.originFile;
    } catch (_) {
      return null;
    }
    if (file == null) return null;
    final stat = await file.stat();
    if (stat.size == 0) return null;
    var name = a.title;
    name ??= await a.titleAsync;
    if (name.isEmpty) name = p.basename(file.path);
    final created = a.createDateTime;
    final folder = DriveController.cleanPath(phoneFolder(album, created, byMonth: byMonth));
    // A different picture with the same name must never replace this one.
    if (_nameTaken(folder, name, taken)) {
      final ext = p.extension(name);
      name = '${p.basenameWithoutExtension(name)} (${a.id})$ext';
    }
    taken.add('$folder/$name');
    return UploadItem(
      path: file.path,
      name: name,
      folder: folder,
      size: stat.size,
      encrypt: drive.encryptNew && drive.crypto != null,
      takenAt: created.toUtc().toIso8601String(),
      tag: 'phone:${a.id}|${stat.size}|${a.modifiedDateTime.millisecondsSinceEpoch}|'
          '${created.millisecondsSinceEpoch}',
      separate: true,
    );
  }

  bool _nameTaken(String folder, String name, Set<String> taken) {
    if (taken.contains('$folder/$name')) return true;
    for (final DriveEntry e in drive.state.entries) {
      if (e.name == name && DriveController.cleanPath(e.folder) == folder) {
        return true;
      }
    }
    return false;
  }

  // ---- Freeing space --------------------------------------------------------

  /// Works out which pictures could leave the phone. Nothing is removed here.
  Future<FreeUpPlan> planFreeUp({void Function(String)? progress}) async {
    final plan = FreeUpPlan();
    if (!await requestAccess()) return plan;
    final candidates = <(String, BackedUpAsset, DriveEntry?, AssetEntity?, int, int)>[];
    final entries = {for (final e in drive.state.entries) e.id: e};
    var n = 0;
    for (final MapEntry(key: id, value: rec) in done.entries) {
      n++;
      if (n % 50 == 0) progress?.call('Looking at $n of ${done.length}');
      final asset = await AssetEntity.fromId(id);
      if (asset == null) continue; // already gone from the phone
      final file = await asset.originFile;
      if (file == null) continue;
      final stat = await file.stat();
      candidates.add((
        id,
        rec,
        entries[rec.entryId],
        asset,
        stat.size,
        asset.modifiedDateTime.millisecondsSinceEpoch,
      ));
    }
    progress?.call('Asking Telegram to confirm the copies…');
    final safe = await drive.confirmSafeCopies([
      for (final c in candidates)
        if (c.$3 != null) c.$3!,
    ]);
    for (final c in candidates) {
      final verdict = canFreeUp(
        record: c.$2,
        entry: c.$3,
        localSize: c.$5,
        localModifiedMs: c.$6,
        confirmedByTelegram: c.$3 != null && safe.contains(c.$3!.id),
        needMirror: drive.mirrorReady,
        keepRecent: Duration(days: keepDays),
        now: DateTime.now(),
      );
      if (verdict == FreeUpBlock.ok) {
        plan.ok.add(FreeUpItem(c.$1, c.$4?.title ?? c.$1, c.$5));
      } else {
        plan.skipped[verdict] = (plan.skipped[verdict] ?? 0) + 1;
      }
    }
    return plan;
  }

  /// Removes the planned pictures from the phone. Android asks the owner to
  /// confirm. Returns how many were removed.
  Future<int> freeUp(FreeUpPlan plan) async {
    if (plan.ok.isEmpty) return 0;
    final removed = await PhotoManager.editor
        .deleteWithIds([for (final i in plan.ok) i.assetId]);
    notifyListeners();
    return removed.length;
  }
}
