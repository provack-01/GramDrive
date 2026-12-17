import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// One file in the drive. Large files are stored as several parts, each part
/// being one Telegram message.
class DriveEntry {
  DriveEntry({
    required this.id,
    required this.name,
    required this.folder,
    required this.size,
    required this.sha256,
    required this.parts,
    required this.uploadedAt,
    List<int>? vaultMsgIds,
    List<int>? mirrorMsgIds,
    this.complete = false,
    this.encrypted = false,
    this.salt = '',
    this.channel = 'main',
    String? modifiedAt,
    this.thumbRef,
    this.trashedAt,
    this.aspect,
    this.inFlightVault,
    this.inFlightMirror,
    String? lineage,
    this.supersededAt,
    this.takenAt,
    this.favorite = false,
    List<String>? albums,
  })  : albums = albums ?? [],
        vaultMsgIds = vaultMsgIds ?? [],
        mirrorMsgIds = mirrorMsgIds ?? [],
        modifiedAt = modifiedAt ?? uploadedAt,
        lineage = lineage ?? id;

  final String id;
  String name;
  String folder;
  final int size;
  final String sha256;
  final int parts;
  final String uploadedAt;
  final List<int> vaultMsgIds;
  final List<int> mirrorMsgIds;
  bool complete;
  final bool encrypted;

  /// Which channel pair holds this file ('main', 'photos', 'videos', ...).
  final String channel;

  /// When the name or folder last changed. The newer change wins when two
  /// devices disagree.
  String modifiedAt;

  /// Where this file's thumbnail sits: [packId, offset, length].
  List<dynamic>? thumbRef;

  /// Set while the file is in the Trash (kept 30 days, then deleted).
  String? trashedAt;

  /// Width divided by height of a picture, for the media wall.
  double? aspect;

  /// The part being sent to the vault, or copied to the mirror, right now.
  /// If the app stops in the middle, this tells it to look in the channel
  /// before sending that part again, so nothing is posted twice.
  int? inFlightVault;
  int? inFlightMirror;

  /// All versions of one file share a lineage. A file starts as its own.
  String lineage;

  /// Set when a newer version took over. The file is then an earlier version:
  /// kept, but not shown in the folder.
  String? supersededAt;

  /// When the picture or video was made (from the file's own date), used by
  /// the timeline. Falls back to the upload time.
  String? takenAt;

  /// Starred by the owner.
  bool favorite;

  /// Albums this file is in. Albums never move or copy anything: they only
  /// list files.
  List<String> albums;

  /// The date the timeline files this under.
  String get shownAt => takenAt ?? uploadedAt;

  void touch() => modifiedAt = DateTime.now().toUtc().toIso8601String();

  /// Random per-file salt (base64) the file's key is derived from.
  final String salt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'folder': folder,
        'size': size,
        'sha256': sha256,
        'parts': parts,
        'uploadedAt': uploadedAt,
        'vaultMsgIds': vaultMsgIds,
        'mirrorMsgIds': mirrorMsgIds,
        'complete': complete,
        'encrypted': encrypted,
        'salt': salt,
        'channel': channel,
        'modifiedAt': modifiedAt,
        'thumbRef': thumbRef,
        'trashedAt': trashedAt,
        'aspect': aspect,
        'inFlightVault': inFlightVault,
        'inFlightMirror': inFlightMirror,
        'lineage': lineage,
        'supersededAt': supersededAt,
        'takenAt': takenAt,
        'favorite': favorite,
        'albums': albums,
      };

  factory DriveEntry.fromJson(Map<String, dynamic> j) => DriveEntry(
        id: j['id'] as String,
        name: j['name'] as String,
        folder: j['folder'] as String? ?? '',
        size: j['size'] as int,
        sha256: j['sha256'] as String,
        parts: j['parts'] as int,
        uploadedAt: j['uploadedAt'] as String,
        vaultMsgIds: (j['vaultMsgIds'] as List).cast<int>().toList(),
        mirrorMsgIds: (j['mirrorMsgIds'] as List).cast<int>().toList(),
        complete: j['complete'] as bool? ?? false,
        encrypted: j['encrypted'] as bool? ?? false,
        salt: j['salt'] as String? ?? '',
        channel: j['channel'] as String? ?? 'main',
        modifiedAt: j['modifiedAt'] as String?,
        thumbRef: (j['thumbRef'] as List?)?.toList(),
        trashedAt: j['trashedAt'] as String?,
        aspect: (j['aspect'] as num?)?.toDouble(),
        inFlightVault: j['inFlightVault'] as int?,
        inFlightMirror: j['inFlightMirror'] as int?,
        lineage: j['lineage'] as String?,
        supersededAt: j['supersededAt'] as String?,
        takenAt: j['takenAt'] as String?,
        favorite: j['favorite'] as bool? ?? false,
        albums: ((j['albums'] as List?) ?? []).cast<String>().toList(),
      );
}

/// What GramDrive remembers locally: which channels it uses, how much it has
/// uploaded each day, and the file index.
class DriveState {
  int? vaultChatId;
  int? mirrorChatId;
  bool mirrorJoined = false;
  String? firstUploadDay;
  int? indexVaultMsgId;
  int? indexMirrorMsgId;

  /// True after the mirror account took over as the vault: the account in
  /// the second slot then plays the vault role.
  bool rolesSwapped = false;

  /// Progress of replacing an account: '', 'newMirror' or 'rebuilding'.
  String recoveryStep = '';

  /// Wrapped encryption keys (safe to store: they need your passphrase).
  Map<String, dynamic>? keyBundle;

  /// Extra channel pairs by key: [vault chat id, mirror chat id].
  final Map<String, List<int>> channels = {};

  /// Folders created on purpose (they may be empty).
  final Set<String> folders = {};

  /// Albums created on purpose (they may be empty).
  final Set<String> albums = {};

  /// Files deleted on purpose (id -> when), so other devices drop them too.
  final Map<String, String> deleted = {};

  /// Thumbnail packs stored in Telegram: id -> {v: vault message, m: mirror
  /// message, e: 1 if sealed}.
  final Map<String, Map<String, int>> packs = {};

  /// Browser settings (view mode, sorting).
  final Map<String, String> ui = {};
  /// This device's name in the shared upload ledger.
  String deviceId = '';

  /// Bytes uploaded per day by each device: device -> day -> bytes. A device
  /// only ever adds to its own row, so merging never loses anyone's count,
  /// and the daily allowance is the sum over all devices.
  final Map<String, Map<String, int>> ledger = {};

  int bytesOn(String day) =>
      ledger.values.fold(0, (sum, days) => sum + (days[day] ?? 0));

  void addBytes(String day, int bytes) {
    final mine = ledger.putIfAbsent(deviceId, () => {});
    mine[day] = (mine[day] ?? 0) + bytes;
  }

  static String newDeviceId() {
    final r = Random.secure();
    return List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join();
  }
  final List<DriveEntry> entries = [];

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'drive_state.json'));
  }

  static Future<DriveState> load() async {
    final state = DriveState();
    final file = await _file();
    if (!await file.exists()) return state;
    final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    state.vaultChatId = j['vaultChatId'] as int?;
    state.mirrorChatId = j['mirrorChatId'] as int?;
    state.mirrorJoined = j['mirrorJoined'] as bool? ?? false;
    state.firstUploadDay = j['firstUploadDay'] as String?;
    state.indexVaultMsgId = j['indexVaultMsgId'] as int?;
    state.indexMirrorMsgId = j['indexMirrorMsgId'] as int?;
    state.rolesSwapped = j['rolesSwapped'] as bool? ?? false;
    state.recoveryStep = j['recoveryStep'] as String? ?? '';
    state.keyBundle = (j['keyBundle'] as Map?)?.cast<String, dynamic>();
    (j['channels'] as Map? ?? {}).forEach((k, v) {
      state.channels['$k'] = (v as List).cast<int>().toList();
    });
    state.folders.addAll(((j['folders'] as List?) ?? []).cast<String>());
    state.albums.addAll(((j['albums'] as List?) ?? []).cast<String>());
    (j['deleted'] as Map? ?? {}).forEach((k, v) => state.deleted['$k'] = '$v');
    (j['packs'] as Map? ?? {}).forEach((k, v) {
      state.packs['$k'] = (v as Map).map((a, b) => MapEntry('$a', b as int));
    });
    (j['ui'] as Map? ?? {}).forEach((k, v) => state.ui['$k'] = '$v');
    state.deviceId = j['deviceId'] as String? ?? newDeviceId();
    (j['ledger'] as Map? ?? {}).forEach((device, days) {
      state.ledger['$device'] = (days as Map).map((d, b) => MapEntry('$d', b as int));
    });
    // Older versions kept one total per day.
    (j['bytesByDay'] as Map? ?? {}).forEach((day, bytes) {
      state.ledger.putIfAbsent(state.deviceId, () => {})['$day'] = bytes as int;
    });
    for (final e in (j['entries'] as List? ?? [])) {
      state.entries.add(DriveEntry.fromJson(e as Map<String, dynamic>));
    }
    return state;
  }

  /// Forgets everything about the drive on this device (not in Telegram).
  void clear() {
    vaultChatId = null;
    mirrorChatId = null;
    mirrorJoined = false;
    firstUploadDay = null;
    indexVaultMsgId = null;
    indexMirrorMsgId = null;
    rolesSwapped = false;
    recoveryStep = '';
    keyBundle = null;
    channels.clear();
    folders.clear();
    albums.clear();
    deleted.clear();
    packs.clear();
    ledger.clear();
    entries.clear();
  }

  /// What gets stored in Telegram, so any device can rebuild the drive.
  Map<String, dynamic> indexJson() {
    final recent = <String, Map<String, int>>{};
    ledger.forEach((device, days) {
      final keys = days.keys.toList()..sort();
      final last = keys.length > 8 ? keys.sublist(keys.length - 8) : keys;
      recent[device] = {for (final d in last) d: days[d]!};
    });
    return {
      'gramdrive': 2,
      'chats': {
        if (vaultChatId != null && mirrorChatId != null)
          'main': [vaultChatId, mirrorChatId],
        ...channels,
      },
      'folders': folders.toList(),
      'albums': albums.toList(),
      'deleted': deleted,
      'packs': packs,
      'firstUploadDay': firstUploadDay,
      'ledger': recent,
      'entries': [for (final e in entries.where((e) => e.complete)) e.toJson()],
    };
  }

  Future<void> save() async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'vaultChatId': vaultChatId,
      'mirrorChatId': mirrorChatId,
      'mirrorJoined': mirrorJoined,
      'firstUploadDay': firstUploadDay,
      'indexVaultMsgId': indexVaultMsgId,
      'indexMirrorMsgId': indexMirrorMsgId,
      'rolesSwapped': rolesSwapped,
      'recoveryStep': recoveryStep,
      'keyBundle': keyBundle,
      'channels': channels,
      'folders': folders.toList(),
      'albums': albums.toList(),
      'ui': ui,
      'deleted': deleted,
      'packs': packs,
      'deviceId': deviceId,
      'ledger': ledger,
      'entries': [for (final e in entries) e.toJson()],
    }));
    await tmp.rename(file.path);
  }
}
