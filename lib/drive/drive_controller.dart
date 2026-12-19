import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:heic_native/heic_native.dart';
import 'package:image/image.dart' as img;
import 'package:fc_native_video_thumbnail/fc_native_video_thumbnail.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../crypto/crypto_vault.dart';
import '../telegram/account.dart';
import '../telegram/td_service.dart';
import '../import/exif_date.dart';
import '../platform/app_log.dart';
import 'auto_file.dart';
import 'checkup.dart';
import 'delete_guard.dart';
import 'drive_state.dart';
import 'health_check.dart';
import 'index_codec.dart';
import 'index_plan.dart';
import 'jpeg_size.dart';
import 'offline_store.dart';
import 'recovery.dart';
import 'restore_test.dart';
import 'timeline.dart';
import 'upload_policy.dart';
import 'versions.dart' as ver;

const _gib = 1024 * 1024 * 1024;
const _mib = 1024 * 1024;

/// Files up to this size go up as one message. Telegram's limit without
/// Premium is 2000 MiB; stay clear of it.
const singleFileLimit = 1900 * _mib;

/// Bigger files are cut into parts of this size, so a failed upload only
/// repeats one part.
const partSize = 512 * _mib;

/// The two chat ids of one channel pair.
class ChatPair {
  const ChatPair(this.vault, this.mirror);
  final int vault;
  final int mirror;
}

/// Which channel a file goes to, from its name.
String categoryOf(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  const photos = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'bmp', 'tif', 'tiff', 'raw', 'dng', 'cr2', 'nef', 'arw'};
  const videos = {'mp4', 'mkv', 'mov', 'avi', 'webm', 'm4v', 'wmv', 'flv', '3gp', 'mts', 'ts'};
  const docs = {'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt', 'md', 'rtf', 'odt', 'ods', 'csv', 'epub', 'json'};
  if (photos.contains(ext)) return 'photos';
  if (videos.contains(ext)) return 'videos';
  if (docs.contains(ext)) return 'docs';
  return 'other';
}

const _channelTitles = {
  'photos': 'GramDrive Photos',
  'videos': 'GramDrive Videos',
  'docs': 'GramDrive Documents',
  'other': 'GramDrive Other',
};

/// Does this caption say "part [part] (counting from 0) of file [entryId]"?
/// Every part GramDrive posts carries such a caption, so a part can be
/// recognised in a channel later.
bool captionIsPart(String? caption, String entryId, int part) {
  if (caption == null || caption.isEmpty) return false;
  try {
    final j = jsonDecode(caption);
    return j is Map && j['gd'] == 1 && j['id'] == entryId && j['i'] == part + 1;
  } catch (_) {
    return false;
  }
}

bool isVideoName(String name) => categoryOf(name) == 'videos';

bool isImageName(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return const {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif'}
      .contains(ext);
}

/// Runs in a background isolate: from one decode, makes a small thumbnail
/// and a mid-size preview (both JPEG). Returns [thumbnail, preview].
List<Uint8List>? _makeImageSet(Uint8List bytes) {
  img.Image? image;
  try {
    image = img.decodeImage(bytes);
  } catch (_) {
    // A broken or unusual file: let the caller try the platform's own
    // codec instead of crashing the whole preview.
    return null;
  }
  if (image == null) return null;
  final upright = img.bakeOrientation(image);
  img.Image fit(int longSide) {
    final longer = upright.width >= upright.height ? upright.width : upright.height;
    if (longer <= longSide) return upright;
    return upright.width >= upright.height
        ? img.copyResize(upright, width: longSide)
        : img.copyResize(upright, height: longSide);
  }

  return [
    Uint8List.fromList(img.encodeJpg(fit(320), quality: 78)),
    Uint8List.fromList(img.encodeJpg(fit(1600), quality: 85)),
  ];
}

/// Lets only a few downloads run at once, so browsing, search and previews
/// never turn into a burst of requests to Telegram.
class _Gate {
  _Gate(this.limit);
  final int limit;
  int _running = 0;
  final _queue = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running >= limit) {
      final turn = Completer<void>();
      _queue.add(turn);
      await turn.future;
    }
    _running++;
    try {
      return await task();
    } finally {
      _running--;
      if (_queue.isNotEmpty) _queue.removeFirst().complete();
    }
  }
}

class VerifyProblem {
  VerifyProblem(this.entry, this.part);
  final DriveEntry entry;
  final int part;
}

class VerifyReport {
  int checked = 0;
  final List<VerifyProblem> missingVault = [];
  final List<VerifyProblem> missingMirror = [];

  bool get clean => missingVault.isEmpty && missingMirror.isEmpty;

  /// Parts missing in the mirror that the vault still has.
  int get repairable => missingMirror
      .where((m) => !missingVault.any((v) => v.entry.id == m.entry.id && v.part == m.part))
      .length;

  String get summary {
    if (clean) return 'Checked $checked parts. Every one is in the vault and the mirror.';
    final lines = <String>['Checked $checked parts.'];
    if (missingMirror.isNotEmpty) {
      lines.add('${missingMirror.length} missing in the mirror '
          '($repairable can be copied again from the vault).');
    }
    if (missingVault.isNotEmpty) {
      lines.add('${missingVault.length} missing in the vault. These cannot be '
          'repaired automatically yet.');
    }
    final names = {
      for (final m in [...missingVault, ...missingMirror]) m.entry.name,
    }.take(5).join(', ');
    lines.add('Affected: $names');
    return lines.join('\n');
  }
}

enum ItemStatus { queued, hashing, uploading, mirroring, done, paused, failed }

class UploadItem {
  UploadItem({
    required this.path,
    required this.name,
    required this.folder,
    required this.size,
    this.encrypt = false,
    this.staged = false,
    this.takenAt,
    this.tag,
    this.separate = false,
  });
  final bool encrypt;

  /// True for files that must never be treated as a newer version of a file
  /// with the same name (pictures from a phone).
  final bool separate;

  /// When the picture was made, if known (ISO time). Phone backup sets it.
  final String? takenAt;

  /// Free text the sender uses to find this item again, for example the
  /// phone's own id for a photo.
  final String? tag;

  /// The drive file this item became, once it is stored.
  String? entryId;

  /// A copy made by the virtual drive: removed once it has been uploaded.
  final bool staged;
  final String path;
  final String name;
  final String folder;
  final int size;
  ItemStatus status = ItemStatus.queued;
  String detail = '';
  double progress = 0;
  bool cancelled = false;
}

/// Tracks the final result of messages being sent. TDLib answers a send
/// immediately with a temporary message; the real result comes later.
class _SendWaiter {
  _SendWaiter(TdClient client) {
    client.updates.listen(_onUpdate);
  }
  final _done = <int, Map<String, dynamic>>{};
  final _waiting = <int, Completer<Map<String, dynamic>>>{};

  void _onUpdate(Map<String, dynamic> u) {
    final type = u['@type'];
    if (type != 'updateMessageSendSucceeded' &&
        type != 'updateMessageSendFailed') {
      return;
    }
    final oldId = u['old_message_id'] as int;
    final waiter = _waiting.remove(oldId);
    if (waiter != null) {
      waiter.complete(u);
    } else {
      _done[oldId] = u;
    }
  }

  /// Completes with the final message id, or throws the send error.
  Future<int> finalId(int temporaryId) async {
    final ready = _done.remove(temporaryId);
    final Map<String, dynamic> u;
    if (ready != null) {
      u = ready;
    } else {
      final c = Completer<Map<String, dynamic>>();
      _waiting[temporaryId] = c;
      u = await c.future;
    }
    if (u['@type'] == 'updateMessageSendFailed') {
      final e = u['error'] as Map<String, dynamic>;
      throw TdError(e['code'] as int? ?? 0, '${e['message']}');
    }
    return (u['message'] as Map<String, dynamic>)['id'] as int;
  }
}

/// One Telegram file being downloaded, readable while it is still arriving.
///
/// Telegram downloads a file from the start. [ensure] waits until the first
/// N bytes are on disk and [read] returns bytes from them, so a video can
/// start playing, or a picture open, before the whole file is here. Only the
/// part that is certainly downloaded is ever read.
/// Something one part of a file can be read from: a download that is still
/// arriving, or a copy kept on this device.
abstract class _PartReader {
  Future<void> ensure(int bytes);
  Future<Uint8List> read(int offset, int length);
}

/// A part kept on this device: always complete.
class _LocalPart implements _PartReader {
  _LocalPart(this.file);
  final File file;

  @override
  Future<void> ensure(int bytes) async {}

  @override
  Future<Uint8List> read(int offset, int length) async {
    final f = await file.open();
    try {
      await f.setPosition(offset);
      return await f.read(length);
    } finally {
      await f.close();
    }
  }
}

class _PartStream implements _PartReader {
  _PartStream(this.who, this.chat, this.message);
  final AccountController who;
  final int chat;
  final int message;

  int? _fileId;
  String? _path;
  int _size = 0;
  int _downloadFrom = 0;
  int _prefix = 0;
  bool _done = false;
  StreamSubscription<Map<String, dynamic>>? _sub;
  Future<void>? starting;
  final _waiting = <Completer<void>>[];
  DateTime used = DateTime.now();

  Future<void> start() => starting ??= _start();

  Future<void> _start() async {
    final m = await who.client.send({
      '@type': 'getMessage',
      'chat_id': chat,
      'message_id': message,
    });
    final file =
        ((m['content'] as Map)['document'] as Map)['document'] as Map<String, dynamic>;
    _fileId = file['id'] as int;
    _size = (file['size'] as int?) ?? 0;
    _apply(file);
    _sub = who.client.updates.listen((u) {
      if (u['@type'] != 'updateFile') return;
      final f = (u['file'] as Map).cast<String, dynamic>();
      if (f['id'] == _fileId) _apply(f);
    });
    if (!_done) await _requestFrom(0);
  }

  Future<void> _requestFrom(int offset) => who.client.send({
        '@type': 'downloadFile',
        'file_id': _fileId,
        'priority': 32,
        'offset': offset,
        'limit': 0,
        'synchronous': false,
      });

  void _apply(Map<String, dynamic> file) {
    final local = (file['local'] as Map).cast<String, dynamic>();
    final path = '${local['path']}';
    if (path.isNotEmpty) _path = path;
    _downloadFrom = (local['download_offset'] as int?) ?? _downloadFrom;
    _prefix = (local['downloaded_prefix_size'] as int?) ?? _prefix;
    _done = local['is_downloading_completed'] == true;
    if (_done && _size > 0) {
      _downloadFrom = 0;
      _prefix = _size;
    }
    final waiting = List.of(_waiting);
    _waiting.clear();
    for (final c in waiting) {
      if (!c.isCompleted) c.complete();
    }
  }

  bool _covers(int bytes) =>
      _done || (bytes >= _downloadFrom && bytes <= _downloadFrom + _prefix);

  /// How far a requested byte can be from what is already downloading
  /// before it counts as a jump (a seek, or a container's metadata sitting
  /// near the end of the file) rather than just reading a bit ahead of
  /// ordinary sequential download.
  static const _jumpGap = 16 * _mib;

  /// Waits until byte [bytes] (an absolute offset in this part) is on disk.
  /// A request far from what is already downloading makes Telegram jump
  /// straight there and download from that point on, the same way Telegram's
  /// own apps support instant seeking, instead of waiting for everything
  /// before it to arrive first.
  @override
  Future<void> ensure(int bytes) async {
    used = DateTime.now();
    await start();
    if (!_covers(bytes) && !_done && (bytes - _downloadFrom).abs() > _jumpGap) {
      await _requestFrom(bytes);
    }
    while (!_done && !_covers(bytes)) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () => throw TdError(0, 'The download stalled'),
      );
    }
  }

  @override
  Future<Uint8List> read(int offset, int length) async {
    used = DateTime.now();
    final file = await File(_path!).open();
    try {
      await file.setPosition(offset);
      return await file.read(length);
    } finally {
      await file.close();
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    if (_fileId != null && !_done) {
      try {
        await who.client.send({
          '@type': 'cancelDownloadFile',
          'file_id': _fileId,
          'only_if_pending': false,
        });
      } catch (_) {}
    }
  }
}

/// Where a video player can read a file from, while it is still arriving.
class StreamTicket {
  const StreamTicket(this.url, this.headers);
  final String url;
  final Map<String, String> headers;
}

/// Sets up the vault and mirror channels, uploads files to the vault with
/// careful pacing, and has the mirror account copy each one.
class DriveController extends ChangeNotifier {
  DriveController({required this.vault, required this.mirror});

  /// The accounts playing each role. They trade places when the mirror
  /// takes over as the vault.
  AccountController vault;
  AccountController mirror;

  final DriveState state = DriveState();
  final List<UploadItem> queue = [];
  String status = 'Not set up yet';
  bool settingUp = false;
  bool running = false;
  bool _loaded = false;
  final _waiters = Expando<_SendWaiter>();

  // One tracker per client, because a replaced account gets a new client.
  _SendWaiter get _vaultWaiter =>
      _waiters[vault.client] ??= _SendWaiter(vault.client);
  _SendWaiter get _mirrorWaiter =>
      _waiters[mirror.client] ??= _SendWaiter(mirror.client);
  final _random = Random();

  /// Gives the video player an address to stream a file from. Set by the app
  /// once the local server can run.
  Future<StreamTicket?> Function(DriveEntry entry)? streamTicket;

  /// Called when uploads start or stop, with a short status line. Android
  /// uses it to show a notification that keeps the app alive in the background.
  void Function(bool active, String text)? onActivity;

  // Counts overlapping long operations (upload run, mirror rebuild/sync) so
  // one finishing first doesn't tell the background service to stop while
  // another is still going.
  int _activityDepth = 0;
  void _beginActivity(String text) {
    _activityDepth++;
    onActivity?.call(true, text);
  }

  void _endActivity() {
    if (_activityDepth > 0) _activityDepth--;
    if (_activityDepth == 0) onActivity?.call(false, '');
  }
  int? _remotePinnedId;
  UploadItem? _current;
  bool _pauseRequested = false;

  /// Set while encryption is unlocked. Null when locked or not set up.
  CryptoVault? crypto;

  /// Whether new uploads are encrypted.
  bool encryptNew = false;
  static const _secure = FlutterSecureStorage(
    mOptions: MacOsOptions(accountName: 'gramdrive', usesDataProtectionKeychain: false),
  );

  bool get hasEncryption => state.keyBundle != null;

  /// Recently used thumbnails and previews, kept in memory. Everything else
  /// is read from disk when it comes on screen. Those of encrypted files are
  /// sealed on disk and only decrypted here, while unlocked.
  final Map<String, Uint8List> _thumbLru = {};
  final Map<String, Uint8List> _previewLru = {};
  final Set<String> _thumbPending = {};
  final Set<String> _thumbMissing = {};
  Timer? _notifyTimer;
  bool _building = false;
  static const _thumbLimit = 800;
  static const _previewLimit = 10;
  static const _cacheBudget = 2 * _gib;

  late final Directory _thumbDir;
  late final Directory _previewDir;
  String previewStatus = '';

  /// Where the virtual drive is mounted (for example 'Z:'), if it is.
  String? driveRoot;

  /// A drive needs only its vault. The mirror is optional, and can be added
  /// at any time.
  bool get isSetUp => state.vaultChatId != null;

  /// True once the saved state has been read.
  bool get loaded => _loaded;

  /// True once a mirror account is attached and joined to the vault.
  bool get mirrorReady =>
      (state.mirrorChatId ?? 0) != 0 && state.mirrorJoined;

  // ---- Daily allowance -------------------------------------------------

  String _today() {
    final n = DateTime.now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }

  /// Your own rules for when and how much to upload.
  UploadPolicy policy = UploadPolicy();

  /// Tells GramDrive what the device is doing (online, Wi-Fi, charging).
  /// Set by the app; without it nothing is held back.
  Future<DeviceConditions> Function()? conditionsProvider;

  /// Why uploading is waiting right now, or '' when it is not.
  String holdReason = '';
  Timer? _retryTimer;

  /// Called for every item that has been stored (or was already stored).
  void Function(UploadItem item)? onItemStored;

  /// Called when a run of uploads ends: how many files were stored, how
  /// many failed, and why it stopped early (if it did).
  void Function(int stored, int failed, String heldBecause)? onRunFinished;
  int _runStored = 0, _runFailed = 0;
  DateTime? _runStartedAt;
  double _runStartBytes = 0;

  /// How long the current run has been going, for a stable average speed
  /// (the per-file pacing gap would make a short recent window too noisy).
  Duration get runElapsed =>
      _runStartedAt == null ? Duration.zero : DateTime.now().difference(_runStartedAt!);

  /// Bytes sent since this run started, excluding anything already done
  /// (e.g. from before a pause) when it began.
  double get runBytesSinceStart => queueDoneBytes - _runStartBytes;

  /// The limit the app works out by itself: new accounts start slowly.
  int get autoCap {
    final first = state.firstUploadDay;
    final days = first == null
        ? 0
        : DateTime.now().difference(DateTime.parse(first)).inDays;
    if (days < 3) return 5 * _gib;
    if (days < 7) return 15 * _gib;
    return 35 * _gib;
  }

  /// How much may go up today: your own limit if you set one.
  int get dailyCap => policy.effectiveCap(autoCap);

  /// Everything uploaded today by all your devices together.
  int get uploadedToday => state.bytesOn(_today());

  // ---- Setup -----------------------------------------------------------

  Future<void>? _loadFuture;

  /// Reads the saved state once; later calls share the same work.
  Future<void> load() => _loadFuture ??= _load();

  Future<void> _load() async {
    if (_loaded) return;
    state.adoptFrom(await DriveState.load());
    _applyRoles();
    final root = await getApplicationSupportDirectory();
    _thumbDir = Directory(p.join(root.path, 'thumbs'))..createSync(recursive: true);
    _previewDir = Directory(p.join(root.path, 'previews'))
      ..createSync(recursive: true);
    // macOS/iOS don't guarantee this directory exists; every temp file this
    // controller writes (index files, thumbnails, download staging) lands here.
    (await getTemporaryDirectory()).createSync(recursive: true);
    final offline = OfflineStore(Directory(p.join(root.path, 'offline')));
    await offline.load();
    _offline = offline;
    unawaited(offline.cleanUp({for (final e in state.entries) e.id}));
    final remembered = await _secure.read(key: 'master_key');
    if (remembered != null && state.keyBundle != null) {
      crypto = CryptoVault.fromMasterKey(
        state.keyBundle!,
        base64.decode(remembered),
      );
      encryptNew = true;
    }
    unawaited(_trimCache());
    await _loadQueue();
    _loaded = true;
    notifyListeners();
    if (isSetUp) {
      status = 'Ready';
      unawaited(syncIndex().then((_) => runOffline()));
      unawaited(purgeOldTrash());
    }
    notifyListeners();
  }

  void _say(String text) {
    status = text;
    notifyListeners();
  }

  Future<int> _createChannel(AccountController a, String title) async {
    final chat = await a.client.send({
      '@type': 'createNewSupergroupChat',
      'title': title,
      'is_forum': false,
      'is_channel': true,
      'description': 'Private storage. Do not share.',
      'message_auto_delete_time': 0,
      'for_import': false,
    });
    return chat['id'] as int;
  }

  /// Creates both private channels and joins the mirror to the vault as an
  /// ordinary subscriber (never an admin).
  Future<void> setUp() async {
    if (settingUp) return;
    settingUp = true;
    try {
      await load();
      if (state.vaultChatId == null) {
        _say('Creating the vault channel…');
        state.vaultChatId = await _createChannel(vault, 'GramDrive Vault');
        await state.save();
      }
      // No mirror yet: that is added later, from the upload tab.
      state.mirrorChatId ??= 0;
      await state.save();
      _say('Ready');
    } on TdError catch (e) {
      _say('Setup failed: ${e.message}');
    } catch (e) {
      _say('Setup failed: $e');
    } finally {
      settingUp = false;
      notifyListeners();
    }
  }

  // ---- Queue -----------------------------------------------------------

  /// How loose files are filed into Year/Month folders: off, media, all.
  AutoFileMode get autoFileMode => autoFileModeOf(state.ui['autoFile']);

  Future<void> addFiles(List<String> paths, {String into = ''}) async {
    final encrypt = encryptNew;
    final mode = autoFileMode;
    for (final path in paths) {
      final file = File(path);
      final name = p.basename(path);
      final taken = await _pictureDate(file);
      final c = categoryOf(name);
      queue.add(UploadItem(
        path: path,
        name: name,
        folder: folderForUpload(
          mode: mode,
          isMedia: c == 'photos' || c == 'videos',
          taken: taken,
          into: cleanPath(into),
        ),
        size: await file.length(),
        encrypt: encrypt,
        takenAt: taken?.toUtc().toIso8601String(),
      ));
    }
    unawaited(_saveQueue());
    notifyListeners();
    unawaited(run());
  }

  /// The date a file was made: a photo's own date, otherwise the date the
  /// file was last changed.
  Future<DateTime?> _pictureDate(File f) async {
    final exif = await exifTakenAt(f);
    if (exif != null) return exif;
    try {
      return (await f.lastModified()).toUtc();
    } catch (_) {
      return null;
    }
  }

  Future<void> addFolder(String dir, {String into = ''}) async {
    final encrypt = encryptNew;
    final root = Directory(dir);
    final base = p.basename(dir);
    await for (final e in root.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final rel = p.relative(p.dirname(e.path), from: dir);
      queue.add(UploadItem(
        path: e.path,
        name: p.basename(e.path),
        folder: cleanPath(
            '$into/${rel == '.' ? base : p.join(base, rel).replaceAll('\\', '/')}'),
        size: await e.length(),
        encrypt: encrypt,
      ));
    }
    unawaited(_saveQueue());
    notifyListeners();
    unawaited(run());
  }

  /// The folder being shown in the browser (where drops and uploads go).
  String browsingFolder = '';

  /// Adds ready-made items to the queue and starts uploading.
  void enqueueItems(List<UploadItem> items) {
    if (items.isEmpty) return;
    queue.addAll(items);
    unawaited(_saveQueue());
    notifyListeners();
    unawaited(run());
  }

  /// Files the virtual drive has accepted but not yet uploaded.
  Iterable<UploadItem> get pendingStaged => queue
      .where((i) => i.staged && i.status != ItemStatus.done && !i.cancelled);

  /// A file written to the virtual drive. It is saved here at once and sent
  /// to Telegram in the background; an older file of the same name goes to
  /// the Trash.
  Future<void> stageUpload(String folder, String name, File file, int size) async {
    final f = cleanPath(folder);
    // An older file of the same name is kept as an earlier version once the
    // new one has finished uploading.
    for (final waiting in pendingStaged
        .where((i) => cleanPath(i.folder) == f && i.name == name)
        .toList()) {
      cancelItem(waiting);
    }
    if (size == 0) {
      // Telegram cannot store an empty file.
      await file.delete();
      return;
    }
    enqueueItems([
      UploadItem(
        path: file.path,
        name: name,
        folder: f,
        size: size,
        encrypt: encryptNew && crypto != null,
        staged: true,
      ),
    ]);
  }

  /// Total size of everything in the queue, and how much of it is sent.
  int get queueTotalBytes =>
      queue.where((i) => !i.cancelled).fold(0, (sum, i) => sum + i.size);

  double get queueDoneBytes => queue.where((i) => !i.cancelled).fold(
      0.0, (sum, i) => sum + i.size * (i.status == ItemStatus.done ? 1.0 : i.progress));

  /// Puts one failed file back in the queue and carries on.
  void retryItem(UploadItem item) {
    if (item.status != ItemStatus.failed) return;
    item.status = ItemStatus.queued;
    item.detail = '';
    item.progress = 0;
    notifyListeners();
    unawaited(run());
  }

  void retryFailed() {
    for (final i in queue.where((i) => i.status == ItemStatus.failed && !i.cancelled)) {
      i.status = ItemStatus.queued;
      i.detail = '';
      i.progress = 0;
    }
    notifyListeners();
    unawaited(run());
  }

  /// Removes everything that has not been stored yet.
  void cancelAll() {
    for (final i in List.of(queue)) {
      if (i.status != ItemStatus.done) cancelItem(i);
    }
  }

  void clearFinished() {
    queue.removeWhere((i) => i.status == ItemStatus.done);
    unawaited(_saveQueue());
    notifyListeners();
  }

  /// Stops after the file part being sent now. Press Resume to carry on.
  void pause() {
    _pauseRequested = true;
    notifyListeners();
  }

  /// Takes a file out of the queue. One that is uploading stops after the
  /// part being sent.
  void cancelItem(UploadItem item) {
    if (identical(item, _current)) {
      item.cancelled = true;
    } else {
      queue.remove(item);
      unawaited(_saveQueue());
      _dropStaged(item);
    }
    notifyListeners();
  }

  void _dropStaged(UploadItem item) {
    if (!item.staged) return;
    final f = File(item.path);
    f.exists().then((yes) => yes ? f.delete() : f, onError: (_) => f);
  }

  Future<File> _queueFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'queue.json'));
  }

  /// The queue survives closing the app: unfinished files are listed again
  /// next time and carry on (parts already sent are not sent twice).
  Future<void> _saveQueue() async {
    try {
      final pending = [
        for (final i in queue)
          if (i.status != ItemStatus.done && !i.cancelled)
            {
              'path': i.path,
              'name': i.name,
              'folder': i.folder,
              'size': i.size,
              'encrypt': i.encrypt,
              'staged': i.staged,
              'takenAt': i.takenAt,
              'tag': i.tag,
              'separate': i.separate,
            },
      ];
      await (await _queueFile()).writeAsString(jsonEncode(pending));
    } catch (_) {
      // Not being able to save the queue must not stop uploads.
    }
  }

  Future<void> _loadQueue() async {
    try {
      final file = await _queueFile();
      if (!await file.exists()) return;
      for (final j in jsonDecode(await file.readAsString()) as List) {
        final m = (j as Map).cast<String, dynamic>();
        queue.add(UploadItem(
          path: m['path'] as String,
          name: m['name'] as String,
          folder: m['folder'] as String? ?? '',
          size: m['size'] as int,
          encrypt: m['encrypt'] as bool? ?? false,
          staged: m['staged'] as bool? ?? false,
          takenAt: m['takenAt'] as String?,
          tag: m['tag'] as String?,
          separate: m['separate'] as bool? ?? false,
        )..detail = 'Waiting. Press Resume to continue.');
      }
    } catch (_) {
      // A damaged queue file is ignored.
    }
  }

  /// Tells listeners to redraw (used while a slider is being dragged).
  void refresh() => notifyListeners();

  File? _policyFile;
  Future<File> _policyPath() async => _policyFile ??=
      File(p.join((await getApplicationSupportDirectory()).path, 'upload_policy.json'));

  Future<void> loadPolicy() async {
    try {
      final f = await _policyPath();
      if (await f.exists()) {
        policy = UploadPolicy.fromJson(
            (jsonDecode(await f.readAsString()) as Map).cast<String, dynamic>());
      }
    } catch (_) {
      // Damaged settings: the safe defaults stay.
    }
    notifyListeners();
  }

  Future<void> savePolicy() async {
    try {
      await (await _policyPath()).writeAsString(jsonEncode(policy.toJson()));
    } catch (_) {}
    notifyListeners();
    // A rule that was blocking uploads may no longer apply.
    if (queue.any((i) => i.status != ItemStatus.done && !i.cancelled)) {
      unawaited(run());
    }
  }

  /// Whether uploading may go on right now, and if not, why. Also covers
  /// the daily limit, so a waiting queue does not read its files again.
  Future<PolicyVerdict> _gate() async {
    final provider = conditionsProvider;
    if (provider != null) {
      DeviceConditions c;
      try {
        c = await provider();
      } catch (_) {
        c = DeviceConditions(now: DateTime.now());
      }
      final v = evaluatePolicy(policy, c);
      if (!v.allowed) return v;
    } else {
      final v = evaluatePolicy(policy, DeviceConditions(now: DateTime.now()));
      if (!v.allowed) return v;
    }
    await _refreshFromOtherDevices();
    if (uploadedToday >= dailyCap) {
      return const PolicyVerdict.wait(
          'Daily limit reached. It carries on by itself tomorrow.',
          Duration(minutes: 15));
    }
    return const PolicyVerdict.go();
  }

  void _holdFor(PolicyVerdict v) {
    holdReason = v.reason;
    _retryTimer?.cancel();
    _retryTimer = Timer(v.retryAfter, () {
      _retryTimer = null;
      // Only files that are waiting; failed ones need a deliberate retry.
      if (queue.any((i) =>
          !i.cancelled &&
          (i.status == ItemStatus.queued || i.status == ItemStatus.paused))) {
        unawaited(run());
      }
    });
  }

  /// Uploads the queue one file at a time.
  Future<void> run() async {
    if (running || !isSetUp) return;
    if (hasEncryption && crypto == null) {
      _say('Unlock encryption to continue');
      return;
    }
    if (!queue.any((i) =>
        !i.cancelled &&
        (i.status == ItemStatus.queued ||
            i.status == ItemStatus.paused ||
            i.status == ItemStatus.failed))) {
      if (holdReason.isNotEmpty) {
        holdReason = '';
        notifyListeners();
      }
      return;
    }
    running = true;
    _pauseRequested = false;
    _runStored = 0;
    _runFailed = 0;
    _runStartedAt = DateTime.now();
    _runStartBytes = queueDoneBytes;
    if (status.startsWith('Unlock')) status = 'Ready';
    _beginActivity('Uploading');
    notifyListeners();
    final tried = <UploadItem>{};
    try {
      // Files added while this runs are picked up too.
      while (!_pauseRequested) {
        final item = queue.cast<UploadItem?>().firstWhere(
              (i) =>
                  !tried.contains(i) &&
                  !i!.cancelled &&
                  (i.status == ItemStatus.queued ||
                      i.status == ItemStatus.paused ||
                      i.status == ItemStatus.failed),
              orElse: () => null,
            );
        if (item == null) break;
        final verdict = await _gate();
        if (!verdict.allowed) {
          _holdFor(verdict);
          for (final w in queue.where((i) => i.status == ItemStatus.queued)) {
            w.detail = verdict.reason;
          }
          onActivity?.call(true, verdict.reason);
          break;
        }
        holdReason = '';
        tried.add(item);
        _current = item;
        await _process(item);
        _current = null;
        if (item.status == ItemStatus.done) {
          _runStored++;
          try {
            onItemStored?.call(item);
          } catch (_) {}
        }
        if (item.status == ItemStatus.failed && !item.cancelled) _runFailed++;
        if (item.cancelled) queue.remove(item);
        if (item.cancelled || item.status == ItemStatus.done) _dropStaged(item);
        unawaited(_saveQueue());
        notifyListeners();
        if (item.status == ItemStatus.paused) {
          // Stopped by a rule in the middle of a file: try again later.
          if (holdReason.isNotEmpty) {
            _holdFor(PolicyVerdict.wait(holdReason, const Duration(minutes: 5)));
          }
          break;
        }
        await Future<void>.delayed(Duration(seconds: policy.gapSeconds(_random)));
      }
      try {
        await flushThumbPacks();
      } catch (_) {
        // Packed with the next batch instead.
      }
      await flushIndex();
    } finally {
      _current = null;
      running = false;
      _endActivity();
      notifyListeners();
      onRunFinished?.call(_runStored, _runFailed, holdReason);
      // New files in a kept folder are saved on this device too.
      unawaited(runOffline());
      // A video whose thumbnail attempt raced the upload itself (still
      // mid-transfer at the time) is swept up here instead of staying
      // blank until someone finds "Make missing video previews".
      unawaited(buildVideoThumbnails());
    }
  }

  // ---- One file --------------------------------------------------------

  void _mark(UploadItem item, ItemStatus s, [String detail = '']) {
    item.status = s;
    item.detail = detail;
    if (running) {
      onActivity?.call(true, '${item.name}${detail.isEmpty ? '' : ': $detail'}');
    }
    notifyListeners();
  }

  /// Makes this entry's thumbnail (and, for a picture, its mid-size preview
  /// too) from the file already on this device, instead of waiting to
  /// re-download the original from Telegram to do it later.
  Future<void> _thumbnailFromUpload(DriveEntry e, File source) async {
    if (_hasThumbOnDisk(e)) return;
    if (isImageName(e.name) && e.size <= 40 * _mib) {
      try {
        await _makeImages(e, source);
      } catch (_) {
        // Caught up later by buildThumbnails() instead.
      }
    } else if (isVideoName(e.name)) {
      try {
        await _makeVideoThumb(e, source);
      } catch (_) {
        // Not every video format can be read by the system.
      }
    }
  }

  Future<void> _process(UploadItem item) async {
    final tmpRoot = await getTemporaryDirectory();
    final tmpDir = Directory(p.join(tmpRoot.path, 'gramdrive_parts'));
    try {
      _mark(item, ItemStatus.hashing, 'Checking file');
      final file = File(item.path);
      final digest = (await sha256.bind(file.openRead()).first).toString();

      // Resume an unfinished upload of the same file, if there is one.
      var entry = state.entries.cast<DriveEntry?>().firstWhere(
            (e) =>
                e!.sha256 == digest &&
                e.name == item.name &&
                e.folder == item.folder,
            orElse: () => null,
          );
      if (entry != null && entry.complete) {
        if (entry.supersededAt != null) {
          // The same content as an earlier version: bring that one back
          // instead of storing it again.
          await restoreVersion(entry.id);
          item.entryId = entry.id;
          _mark(item, ItemStatus.done, 'Brought back an earlier version');
        } else if (entry.trashedAt != null) {
          entry.trashedAt = null; // uploading it again puts it back
          entry.touch();
          await _changed();
          item.entryId = entry.id;
          _mark(item, ItemStatus.done, 'Put back from the Trash');
        } else {
          item.entryId = entry.id;
          _mark(item, ItemStatus.done, 'Already stored');
        }
        return;
      }
      final encrypt = item.encrypt;
      if (encrypt && crypto == null) throw TdError(0, 'Unlock encryption first');
      final parts =
          item.size <= singleFileLimit ? 1 : (item.size / partSize).ceil();
      entry ??= DriveEntry(
        id: '${DateTime.now().microsecondsSinceEpoch}',
        name: item.name,
        folder: item.folder,
        size: item.size,
        sha256: digest,
        parts: parts,
        uploadedAt: DateTime.now().toUtc().toIso8601String(),
        encrypted: encrypt,
        salt: encrypt ? base64.encode(CryptoVault.newFileSalt()) : '',
        channel: categoryOf(item.name),
        takenAt: item.takenAt ?? await _fileDate(file),
      );
      if (!state.entries.contains(entry)) state.entries.add(entry);
      if (entry.encrypted && crypto == null) {
        throw TdError(0, 'Unlock encryption first');
      }
      // Made now, from the file already on this device, so viewing it later
      // never has to re-download the original just to show a picture, and a
      // paused or failed upload still gets a thumbnail.
      await _thumbnailFromUpload(entry, file);
      _mark(item, ItemStatus.uploading, 'Preparing channel');
      final pair = await ensureChannel(entry.channel);

      for (var i = entry.vaultMsgIds.length; i < parts; i++) {
        if (item.cancelled) {
          await state.save();
          _mark(item, ItemStatus.failed, 'Cancelled');
          return;
        }
        if (_pauseRequested) {
          await state.save();
          _mark(item, ItemStatus.paused, 'Paused');
          return;
        }
        item.progress = i / parts;
        final start = parts == 1 ? 0 : i * partSize;
        final thisPart =
            parts == 1 ? item.size : min(partSize, item.size - start);
        // Stay inside today's allowance, counting every device, and inside
        // the owner's rules (Wi-Fi, charger, hours).
        final verdict = await _gate();
        if (!verdict.allowed) {
          await state.save();
          holdReason = verdict.reason;
          _mark(item, ItemStatus.paused, verdict.reason);
          return;
        }
        await _refreshFromOtherDevices();
        if (uploadedToday + thisPart > dailyCap) {
          await state.save();
          holdReason = 'Daily limit reached. It carries on by itself tomorrow.';
          _mark(item, ItemStatus.paused, holdReason);
          return;
        }
        final partWord = parts == 1 ? null : 'Part ${i + 1} of $parts';
        _mark(item, ItemStatus.uploading, partWord ?? 'Uploading');
        String path = item.path;
        File? partFile;
        final suffix =
            parts == 1 ? '' : '.${(i + 1).toString().padLeft(3, '0')}';
        if (entry.encrypted) {
          await tmpDir.create(recursive: true);
          partFile = File(p.join(tmpDir.path, '${entry.id}$suffix.gde'));
          _mark(item, ItemStatus.uploading,
              partWord == null ? 'Encrypting' : 'Encrypting $partWord');
          await crypto!.encryptPart(
            source: file,
            start: start,
            length: thisPart,
            partIndex: i,
            fileSalt: base64.decode(entry.salt),
            out: partFile,
          );
          path = partFile.path;
          _mark(item, ItemStatus.uploading, partWord ?? 'Uploading');
        } else if (parts > 1) {
          await tmpDir.create(recursive: true);
          partFile = await _writePart(file, i, tmpDir.path, item.name);
          path = partFile.path;
        }
        try {
          // Encrypted uploads carry no file name: it is inside the index.
          final caption = jsonEncode(entry.encrypted
              ? {'gd': 1, 'id': entry.id, 'i': i + 1, 'c': parts, 'e': 1}
              : {
                  'gd': 1,
                  'id': entry.id,
                  'n': item.name,
                  'i': i + 1,
                  'c': parts,
                  's': item.size,
                });
          int? existing;
          if (entry.inFlightVault == i) {
            // This part was being sent when something stopped. It may be in
            // the channel already: check before sending it a second time.
            _mark(item, ItemStatus.uploading, 'Checking an interrupted upload');
            existing = await _reconcilePart(vault, pair.vault, entry.id, i);
          }
          final int id;
          if (existing != null) {
            id = existing;
          } else {
            entry.inFlightVault = i;
            await state.save();
            id = await _withFloodWait(
              item,
              () => _sendDocument(
                vault,
                _vaultWaiter,
                pair.vault,
                path,
                caption,
                onProgress: (sent, total) {
                  item.progress = (i + sent / total) / parts;
                  _scheduleNotify();
                },
              ),
            );
          }
          entry.inFlightVault = null;
          entry.vaultMsgIds.add(id);
          state.firstUploadDay ??= _today();
          state.addBytes(_today(), thisPart);
          await state.save();
        } finally {
          if (partFile != null && await partFile.exists()) {
            await partFile.delete();
          }
        }
        if (i < parts - 1) {
          await Future<void>.delayed(Duration(seconds: 3 + _random.nextInt(6)));
        }
      }

      await _mirrorEntry(item, entry);
      entry.complete = true;
      await state.save();
      if (!item.separate) await _keepAsVersion(entry);
      _scheduleIndex();
      item.progress = 1;
      item.entryId = entry.id;
      _mark(item, ItemStatus.done, 'Stored in vault and mirror');
    } on TdError catch (e) {
      AppLog.write('Upload failed: ${e.message}', level: 'error');
      _mark(item, ItemStatus.failed, e.message);
    } catch (e) {
      AppLog.write('Upload failed: $e', level: 'error');
      _mark(item, ItemStatus.failed, '$e');
    }
  }

  Future<File> _writePart(
    File source,
    int index,
    String dir,
    String name,
  ) async {
    final out = File(p.join(
      dir,
      '$name.${(index + 1).toString().padLeft(3, '0')}',
    ));
    final reader = await source.open();
    final writer = await out.open(mode: FileMode.write);
    try {
      await reader.setPosition(index * partSize);
      var left = min(partSize, await source.length() - index * partSize);
      while (left > 0) {
        final chunk = await reader.read(min(8 * _mib, left));
        if (chunk.isEmpty) break;
        await writer.writeFrom(chunk);
        left -= chunk.length;
      }
    } finally {
      await reader.close();
      await writer.close();
    }
    return out;
  }

  /// Looks at the latest messages in a channel for part [part] of a file.
  /// Returns the id of a finished copy if there is one, and the ids of any
  /// copy that is still stuck mid-send (those are cancelled by the caller).
  Future<({int? sent, List<int> pending})> _findPosted(
    AccountController who,
    int chat,
    String entryId,
    int part,
  ) async {
    int? sent;
    final pending = <int>[];
    try {
      final history = await who.client.send({
        '@type': 'getChatHistory',
        'chat_id': chat,
        'from_message_id': 0,
        'offset': 0,
        'limit': 50,
        'only_local': false,
      });
      for (final m in (history['messages'] as List? ?? [])) {
        if (m is! Map) continue;
        final content = m['content'];
        if (content is! Map || content['@type'] != 'messageDocument') continue;
        final text = (content['caption'] as Map?)?['text'] as String?;
        if (!captionIsPart(text, entryId, part)) continue;
        if (m['sending_state'] == null) {
          sent ??= m['id'] as int;
        } else {
          pending.add(m['id'] as int);
        }
      }
    } on TdError {
      // If the channel cannot be read, fall back to sending again.
    }
    return (sent: sent, pending: pending);
  }

  /// After an interruption: reuse a part that did get posted, and cancel one
  /// that was left half-sent. Returns the id to reuse, or null to send anew.
  Future<int?> _reconcilePart(
    AccountController who,
    int chat,
    String entryId,
    int part,
  ) async {
    final found = await _findPosted(who, chat, entryId, part);
    if (found.pending.isNotEmpty) {
      try {
        await who.client.send({
          '@type': 'deleteMessages',
          'chat_id': chat,
          'message_ids': found.pending,
          'revoke': true,
        });
      } on TdError {
        // Already gone.
      }
    }
    return found.sent;
  }

  Future<int> _sendDocument(
    AccountController who,
    _SendWaiter waiter,
    int chatId,
    String path,
    String caption, {
    void Function(int sent, int total)? onProgress,
  }) async {
    final message = await who.client.send({
      '@type': 'sendMessage',
      'chat_id': chatId,
      'input_message_content': {
        '@type': 'inputMessageDocument',
        'document': {'@type': 'inputFileLocal', 'path': path},
        'disable_content_type_detection': true,
        'caption': {'@type': 'formattedText', 'text': caption},
      },
    });
    StreamSubscription<Map<String, dynamic>>? progress;
    if (onProgress != null) {
      final fileId =
          (((message['content'] as Map)['document'] as Map)['document'] as Map)['id'];
      progress = who.client.updates.listen((u) {
        if (u['@type'] != 'updateFile') return;
        final f = u['file'] as Map;
        if (f['id'] != fileId) return;
        final sent = ((f['remote'] as Map)['uploaded_size'] as int?) ?? 0;
        final size = (f['size'] as int?) ?? 0;
        final total = size > 0 ? size : ((f['expected_size'] as int?) ?? 0);
        if (total > 0) onProgress(sent, total);
      });
    }
    try {
      return await waiter.finalId(message['id'] as int);
    } finally {
      await progress?.cancel();
    }
  }

  /// Telegram answers "retry after N" when it wants us to slow down. Wait
  /// that long (plus a margin) and try again instead of hammering it.
  Future<T> _withFloodWait<T>(UploadItem? item, Future<T> Function() op) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await op();
      } on TdError catch (e) {
        if (e.code != 429 || attempt >= 8) rethrow;
        final seconds =
            int.tryParse(RegExp(r'(\d+)').firstMatch(e.message)?.group(1) ?? '') ??
                30;
        final wait = seconds + 5 + _random.nextInt(10);
        if (item != null) {
          _mark(item, ItemStatus.uploading, 'Telegram asked to wait ${wait}s');
        }
        await Future<void>.delayed(Duration(seconds: wait));
      }
    }
  }

  // ---- Mirroring -------------------------------------------------------

  /// The mirror account copies each vault message into its own channel on
  /// Telegram's servers. Nothing is uploaded a second time.
  Future<void> _mirrorEntry(UploadItem? item, DriveEntry entry) async {
    if (!mirrorReady) return;
    if ((await ensureChannel(entry.channel)).mirror == 0) return;
    for (var i = entry.mirrorMsgIds.length; i < entry.vaultMsgIds.length; i++) {
      if (item != null) {
        _mark(item, ItemStatus.mirroring, 'Copying part ${i + 1} to mirror');
      }
      final pair = await ensureChannel(entry.channel);
      int? reused;
      if (entry.inFlightMirror == i) {
        // Copied just before something stopped? Look in the mirror first.
        reused = await _reconcilePart(mirror, pair.mirror, entry.id, i);
      }
      final int copied;
      if (reused != null) {
        copied = reused;
      } else {
        entry.inFlightMirror = i;
        await state.save();
        copied = await _forward(entry.vaultMsgIds[i], pair);
      }
      entry.inFlightMirror = null;
      entry.mirrorMsgIds.add(copied);
      await state.save();
      await Future<void>.delayed(Duration(seconds: 2 + _random.nextInt(4)));
    }
  }

  Future<int> _forward(int vaultMessageId, ChatPair pair) async {
    for (var attempt = 0;; attempt++) {
      try {
        // Make sure the mirror account has seen the message first.
        try {
          await mirror.client.send({
            '@type': 'getMessage',
            'chat_id': pair.vault,
            'message_id': vaultMessageId,
          });
        } on TdError {
          // Not delivered to the mirror yet: the retry below handles it.
        }
        final r = await mirror.client.send({
          '@type': 'forwardMessages',
          'chat_id': pair.mirror,
          'from_chat_id': pair.vault,
          'message_ids': [vaultMessageId],
          'send_copy': true,
          'remove_caption': false,
        });
        final sent = (r['messages'] as List).isEmpty
            ? null
            : (r['messages'] as List).first as Map<String, dynamic>?;
        if (sent == null) {
          // Telegram returns nothing when the mirror cannot see the message
          // yet. Wait and try again before giving up.
          if (attempt < 8) {
            await Future<void>.delayed(Duration(seconds: 4 + attempt * 2));
            continue;
          }
          throw TdError(0, 'Telegram did not copy the message');
        }
        return await _mirrorWaiter.finalId(sent['id'] as int);
      } on TdError catch (e) {
        final notYet = e.code == 400 && e.message.contains('not found');
        if (notYet && attempt < 8) {
          await Future<void>.delayed(Duration(seconds: 4 + attempt * 2));
          continue;
        }
        if (e.code == 429 && attempt < 8) {
          final s = int.tryParse(
                  RegExp(r'(\d+)').firstMatch(e.message)?.group(1) ?? '') ??
              30;
          await Future<void>.delayed(Duration(seconds: s + 5));
          continue;
        }
        rethrow;
      }
    }
  }

  /// Copies anything that is in the vault but not yet in the mirror.
  Future<void> syncMirror() async {
    if (!mirrorReady) {
      _say('There is no mirror account yet');
      return;
    }
    _beginActivity('Syncing mirror');
    try {
      for (final entry in state.entries
          .where((e) => e.vaultMsgIds.length == e.parts)) {
        await _mirrorEntry(null, entry);
        entry.complete = true;
        await state.save();
      }
      await _publishIndex();
      _say('Mirror is up to date');
    } on TdError catch (e) {
      _say('Mirror sync failed: ${e.message}');
    } finally {
      _endActivity();
    }
  }

  // ---- Channels ----------------------------------------------------------

  ChatPair? chatsOf(String key) {
    if (key == 'main') {
      final v = state.vaultChatId;
      final m = state.mirrorChatId;
      return v == null || m == null ? null : ChatPair(v, m);
    }
    final ids = state.channels[key];
    return ids == null ? null : ChatPair(ids[0], ids[1]);
  }

  /// Makes sure the channel pair for [key] exists: a private vault channel,
  /// a private mirror channel, and the mirror joined to the vault. Created
  /// only when the first file of that kind arrives, with pauses in between.
  /// Whether [who]'s session knows [chatId], loading its dialog list first
  /// if needed (a fresh TDLib session, e.g. after a database reset, doesn't
  /// know about saved chat ids until the dialog list has been loaded once).
  Future<bool> _chatKnown(AccountController who, int chatId) async {
    Future<bool> known() async {
      try {
        await who.client.send({'@type': 'getChat', 'chat_id': chatId});
        return true;
      } on TdError {
        return false;
      }
    }

    if (await known()) return true;
    for (final list in const ['chatListMain', 'chatListArchive']) {
      for (var i = 0; i < 30; i++) {
        try {
          await who.client.send({
            '@type': 'loadChats',
            'chat_list': {'@type': list},
            'limit': 100,
          });
        } on TdError catch (e) {
          if (e.code == 404) break; // everything is loaded
          rethrow;
        }
      }
      if (await known()) return true;
    }
    return false;
  }

  Future<ChatPair> ensureChannel(String key) async {
    final existing = chatsOf(key);
    if (existing != null) {
      final vaultOk = await _chatKnown(vault, existing.vault);
      final mirrorOk =
          existing.mirror == 0 || await _chatKnown(mirror, existing.mirror);
      if (vaultOk && mirrorOk) return existing;
      // Stale reference: this account's session has no record of the chat
      // (e.g. a database reset, or the channel was left/deleted). Forget it
      // and make a fresh one below instead of failing forever.
      state.channels.remove(key);
      await state.save();
    }
    final title = _channelTitles[key] ?? 'GramDrive $key';
    final vaultChat = await _createChannel(vault, title);
    if (!mirrorReady) {
      state.channels[key] = [vaultChat, 0];
      await state.save();
      return ChatPair(vaultChat, 0);
    }
    await Future<void>.delayed(Duration(seconds: 8 + _random.nextInt(8)));
    final mirrorChat = await _createChannel(mirror, '$title (mirror)');
    final link = await vault.client.send({
      '@type': 'createChatInviteLink',
      'chat_id': vaultChat,
      'name': 'mirror',
      'expiration_date': 0,
      'member_limit': 1,
      'creates_join_request': false,
    });
    try {
      await mirror.client.send({
        '@type': 'joinChatByInviteLink',
        'invite_link': link['invite_link'],
      });
    } on TdError catch (e) {
      if (!e.message.contains('USER_ALREADY_PARTICIPANT')) rethrow;
    }
    state.channels[key] = [vaultChat, mirrorChat];
    await state.save();
    return ChatPair(vaultChat, mirrorChat);
  }

  // ---- Folders and organising --------------------------------------------

  static String cleanPath(String path) {
    final parts = path
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..');
    return parts.join('/');
  }

  /// Every folder that exists: the ones made on purpose, the ones files sit
  /// in, and all their parents.
  Set<String> get allFolders {
    final out = <String>{};
    void add(String path) {
      var current = '';
      for (final part in cleanPath(path).split('/')) {
        if (part.isEmpty) continue;
        current = current.isEmpty ? part : '$current/$part';
        out.add(current);
      }
    }

    state.folders.forEach(add);
    for (final e in liveEntries) {
      add(e.folder);
    }
    return out;
  }

  /// Files that are stored and not in the Trash.
  Iterable<DriveEntry> get liveEntries => state.entries
      .where((e) => e.complete && e.trashedAt == null && e.supersededAt == null);

  /// Files in the Trash, newest first.
  List<DriveEntry> get trashed => state.entries
      .where((e) => e.complete && e.trashedAt != null)
      .toList()
    ..sort((a, b) => b.trashedAt!.compareTo(a.trashedAt!));

  Iterable<DriveEntry> entriesIn(String folder) => liveEntries
      .where((e) => cleanPath(e.folder) == cleanPath(folder));

  /// Folders directly inside [folder].
  List<String> subfolders(String folder) {
    final base = cleanPath(folder);
    final prefix = base.isEmpty ? '' : '$base/';
    final out = <String>[];
    for (final f in allFolders) {
      if (!f.startsWith(prefix) || f == base) continue;
      if (!f.substring(prefix.length).contains('/')) out.add(f);
    }
    out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return out;
  }

  /// Saves the change and refreshes the index in the background.
  Future<void> _changed() async {
    await state.save();
    notifyListeners();
    _scheduleIndex();
  }

  Future<void> createFolder(String path) async {
    final clean = cleanPath(path);
    if (clean.isEmpty) return;
    state.folders.add(clean);
    await _changed();
  }

  Future<void> renameFolder(String from, String to) async {
    final src = cleanPath(from);
    final dst = cleanPath(to);
    if (src.isEmpty || dst.isEmpty || src == dst) return;
    if (dst.startsWith('$src/')) {
      throw TdError(0, 'A folder cannot be moved into itself');
    }
    String swap(String path) {
      final c = cleanPath(path);
      if (c == src) return dst;
      if (c.startsWith('$src/')) return dst + c.substring(src.length);
      return path;
    }

    for (final e in state.entries) {
      final next = swap(e.folder);
      if (next != e.folder) {
        e.folder = next;
        e.touch();
      }
    }
    final moved = state.folders.map(swap).toSet();
    state.folders
      ..clear()
      ..addAll(moved);
    await _changed();
  }

  Future<void> moveEntries(Iterable<String> ids, String folder) async {
    final target = cleanPath(folder);
    final wanted = ids.toSet();
    for (final e in state.entries.where((e) => wanted.contains(e.id))) {
      e.folder = target;
      e.touch();
    }
    await _changed();
  }

  Future<String?> _fileDate(File f) async =>
      (await _pictureDate(f))?.toIso8601String();

  // ---- Favourites and albums -------------------------------------------

  Future<void> setFavorite(Iterable<String> ids, bool value) async {
    final wanted = ids.toSet();
    for (final e in state.entries.where((e) => wanted.contains(e.id))) {
      if (e.favorite == value) continue;
      e.favorite = value;
      e.touch();
    }
    await _changed();
  }

  /// Stars a file, archives it and puts it in albums, for something that was
  /// imported. Adds only: it never removes a star, un-archives, or drops an
  /// album.
  Future<void> applyImportedMeta(
    String entryId, {
    bool favorite = false,
    bool archived = false,
    List<String> albums = const [],
  }) async {
    final matches = state.entries.where((e) => e.id == entryId);
    if (matches.isEmpty) return;
    final e = matches.first;
    var changed = false;
    if (favorite && !e.favorite) {
      e.favorite = true;
      changed = true;
    }
    if (archived && !e.archived) {
      e.archived = true;
      changed = true;
    }
    final merged = {...e.albums, ...albums}.toList()..sort();
    if (merged.length != e.albums.length) {
      e.albums = merged;
      state.albums.addAll(albums);
      changed = true;
    }
    if (changed) {
      e.touch();
      await _changed();
    }
  }

  // ---- Kept on this device -----------------------------------------------

  OfflineStore? _offline;
  bool offlineBusy = false;
  String offlineStatus = '';
  int offlineFailed = 0;
  Timer? _offlineTimer;

  /// True when this device holds every part of the file.
  bool isKeptOffline(DriveEntry e) => _offline?.isComplete(e.id) ?? false;

  /// The file, or its folder, was chosen to be kept (it may still be arriving).
  bool isChosenOffline(DriveEntry e) => _offline?.isWanted(e) ?? false;

  int get offlineBytes => _offline?.usedBytes ?? 0;
  int get offlineCount => _offline?.complete.length ?? 0;
  Set<String> get offlineFolders => {...?_offline?.folders};

  Future<void> keepOffline(Iterable<String> ids) async {
    final store = _offline;
    if (store == null) return;
    store.files.addAll(ids);
    await store.save();
    notifyListeners();
    unawaited(runOffline());
  }

  Future<void> keepFolderOffline(String folder) async {
    final store = _offline;
    if (store == null) return;
    store.folders.add(cleanPath(folder));
    await store.save();
    notifyListeners();
    unawaited(runOffline());
  }

  Future<void> removeOffline(Iterable<String> ids) async {
    await _offline?.remove(ids);
    notifyListeners();
  }

  Future<void> removeFolderOffline(String folder) async {
    final store = _offline;
    if (store == null) return;
    final f = cleanPath(folder);
    store.folders.remove(f);
    // What was kept only because of the folder goes with it.
    final drop = [
      for (final e in state.entries)
        if (store.isComplete(e.id) &&
            !store.files.contains(e.id) &&
            !store.isWanted(e))
          e.id,
    ];
    await store.remove(drop);
    notifyListeners();
  }

  Future<void> clearOffline() async {
    await _offline?.removeAll();
    notifyListeners();
  }

  /// Copies the chosen files to this device, one at a time, in the order they
  /// were chosen. Waits quietly when offline or on mobile data (if Wi-Fi only).
  Future<void> runOffline() async {
    final store = _offline;
    if (store == null || offlineBusy || !isSetUp) return;
    offlineBusy = true;
    offlineFailed = 0;
    notifyListeners();
    try {
      final todo = [
        for (final e in state.entries)
          if (e.complete &&
              e.trashedAt == null &&
              e.supersededAt == null &&
              store.isWanted(e) &&
              !store.isComplete(e.id))
            e,
      ];
      var done = 0;
      for (final e in todo) {
        final provider = conditionsProvider;
        if (provider != null) {
          final c = await provider();
          if (!c.online || (policy.wifiOnly && c.onMobileData && !c.unmetered)) {
            offlineStatus = 'Waiting for ${c.online ? 'Wi-Fi' : 'the internet'} to save files on this device';
            _offlineTimer?.cancel();
            _offlineTimer = Timer(const Duration(minutes: 2), () => unawaited(runOffline()));
            return;
          }
        }
        offlineStatus = 'Saving on this device: ${++done} of ${todo.length}';
        notifyListeners();
        try {
          for (var i = 0; i < e.parts; i++) {
            final target = store.partFile(e.id, i);
            if (await target.exists() && await target.length() > 0) {
              continue;
            }
            final from = File(await _download(e, i));
            await target.parent.create(recursive: true);
            final tmp = File('${target.path}.tmp');
            await from.copy(tmp.path);
            if (await target.exists()) await target.delete();
            await tmp.rename(target.path);
            // The copy kept here replaces Telegram's temporary one.
            await _forgetPart(e, i);
          }
          await store.markComplete(e);
        } catch (_) {
          offlineFailed++;
        }
        notifyListeners();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      offlineStatus = offlineFailed > 0
          ? '$offlineFailed files could not be saved. They are tried again later.'
          : '';
      if (offlineFailed > 0) {
        _offlineTimer?.cancel();
        _offlineTimer = Timer(const Duration(minutes: 15), () => unawaited(runOffline()));
      }
    } finally {
      offlineBusy = false;
      notifyListeners();
    }
  }

  /// Hides files from the timeline (or brings them back). Nothing is deleted.
  Future<void> setArchived(Iterable<String> ids, bool value) async {
    final wanted = ids.toSet();
    for (final e in state.entries.where((e) => wanted.contains(e.id))) {
      if (e.archived == value) continue;
      e.archived = value;
      e.touch();
    }
    await _changed();
  }

  Iterable<DriveEntry> get archivedMedia => allMedia.where((e) => e.archived);

  /// Names of all albums, sorted.
  List<String> get albumList =>
      albumNames(state.entries.where((e) => e.complete), state.albums);

  Future<void> createAlbum(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) return;
    state.albums.add(clean);
    await _changed();
  }

  Future<void> addToAlbum(Iterable<String> ids, String album) async {
    final wanted = ids.toSet();
    state.albums.add(album);
    for (final e in state.entries.where((e) => wanted.contains(e.id))) {
      if (e.albums.contains(album)) continue;
      e.albums = [...e.albums, album]..sort();
      e.touch();
    }
    await _changed();
  }

  Future<void> removeFromAlbum(Iterable<String> ids, String album) async {
    final wanted = ids.toSet();
    for (final e in state.entries.where((e) => wanted.contains(e.id))) {
      if (!e.albums.contains(album)) continue;
      e.albums = e.albums.where((a) => a != album).toList();
      e.touch();
    }
    await _changed();
  }

  Future<void> renameAlbum(String from, String to) async {
    final clean = to.trim();
    if (clean.isEmpty || clean == from) return;
    state.albums
      ..remove(from)
      ..add(clean);
    for (final e in state.entries.where((e) => e.albums.contains(from))) {
      e.albums = [for (final a in e.albums) a == from ? clean : a]..sort();
      e.touch();
    }
    await _changed();
  }

  /// Removes the album only: the files stay where they are.
  Future<void> deleteAlbum(String name) async {
    state.albums.remove(name);
    for (final e in state.entries.where((e) => e.albums.contains(name))) {
      e.albums = e.albums.where((a) => a != name).toList();
      e.touch();
    }
    await _changed();
  }

  Iterable<DriveEntry> inAlbum(String name) =>
      liveEntries.where((e) => e.albums.contains(name));

  Iterable<DriveEntry> get favorites => liveEntries.where((e) => e.favorite);

  /// Pictures and videos, for the timeline.
  Iterable<DriveEntry> get allMedia => liveEntries.where((e) {
        final c = categoryOf(e.name);
        return c == 'photos' || c == 'videos';
      });

  /// Pictures and videos shown in the timeline (not archived).
  Iterable<DriveEntry> get mediaEntries => allMedia.where((e) => !e.archived);

  Future<void> renameEntry(String id, String name) async {
    final clean = name.trim().replaceAll(RegExp(r'[\\/]'), '_');
    if (clean.isEmpty) return;
    for (final e in state.entries.where((e) => e.id == id)) {
      e.name = clean;
      e.touch();
    }
    await _changed();
  }

  /// Deletes files from both channels (and from the index).
  /// How careful to be before removing [ids]: see [assessDelete].
  DeleteLevel deleteLevel(Iterable<String> ids, {required bool permanent}) {
    final wanted = ids.toSet();
    final count = state.entries.where((e) => wanted.contains(e.id)).length;
    final total = state.entries.where((e) => e.complete).length;
    return assessDelete(count: count, total: total, permanent: permanent);
  }

  int bytesOf(Iterable<String> ids) {
    final wanted = ids.toSet();
    return state.entries
        .where((e) => wanted.contains(e.id))
        .fold(0, (sum, e) => sum + e.size);
  }

  /// Files you can see (earlier versions are not counted).
  int get completeCount =>
      state.entries.where((e) => e.complete && e.supersededAt == null).length;

  /// Deletes files from Telegram for good. A large delete throws
  /// [MassDeleteBlocked] unless [confirmedMass] says the person typed the
  /// confirmation, so no screen or script can skip the check.
  Future<void> deleteEntries(Iterable<String> ids, {bool confirmedMass = false}) async {
    final wanted = ids.toSet();
    if (!confirmedMass &&
        deleteLevel(wanted, permanent: true) == DeleteLevel.typed) {
      throw MassDeleteBlocked(
        state.entries.where((e) => wanted.contains(e.id)).length,
        completeCount,
      );
    }
    // Deleting a current file takes its earlier versions with it, so none are
    // left behind. Deleting one earlier version removes only that one.
    final lineages = state.entries
        .where((e) => wanted.contains(e.id) && e.supersededAt == null)
        .map((e) => e.lineage)
        .toSet();
    wanted.addAll(state.entries
        .where((e) => e.supersededAt != null && lineages.contains(e.lineage))
        .map((e) => e.id));
    for (final e in state.entries.where((e) => wanted.contains(e.id)).toList()) {
      final pair = chatsOf(e.channel);
      if (pair != null) {
        if (e.vaultMsgIds.isNotEmpty) {
          await vault.client.send({
            '@type': 'deleteMessages',
            'chat_id': pair.vault,
            'message_ids': e.vaultMsgIds,
            'revoke': true,
          });
        }
        final mirrored = e.mirrorMsgIds.where((id) => id > 0).toList();
        if (mirrored.isNotEmpty && mirrorReady && pair.mirror != 0) {
          try {
            await mirror.client.send({
              '@type': 'deleteMessages',
              'chat_id': pair.mirror,
              'message_ids': mirrored,
              'revoke': true,
            });
          } on TdError {
            // The mirror copy may already be gone.
          }
        }
      }
      state.entries.remove(e);
      state.deleted[e.id] = DateTime.now().toUtc().toIso8601String();
      unawaited(_offline?.remove([e.id]) ?? Future<void>.value());
      _thumbLru.remove(e.id);
      _previewLru.remove(e.id);
      for (final f in [
        _tierFile(e),
        _thumbFile(e, sealed: false),
        _thumbFile(e, sealed: true),
        File(p.join(_previewDir.path, '${e.id}${p.extension(e.name)}')),
      ]) {
        if (await f.exists()) await f.delete();
      }
    }
    await _changed();
  }

  // ---- Check my drive -------------------------------------------------------

  Future<ChannelFacts> _channelFacts(AccountController who, int chat, String role) async {
    try {
      final c = await who.client.send({'@type': 'getChat', 'chat_id': chat});
      final type = (c['type'] as Map?)?.cast<String, dynamic>() ?? {};
      if (type['@type'] != 'chatTypeSupergroup') {
        return ChannelFacts(role: role, isChannel: false);
      }
      final sg = await who.client
          .send({'@type': 'getSupergroup', 'supergroup_id': type['supergroup_id']});
      final names = ((sg['usernames'] as Map?)?['active_usernames'] as List?) ?? const [];
      final legacy = '${sg['username'] ?? ''}';
      final status = (sg['status'] as Map?)?['@type'];
      return ChannelFacts(
        role: role,
        isChannel: type['is_channel'] == true,
        isPrivate: names.isEmpty && legacy.isEmpty,
        isOwner: status == 'chatMemberStatusCreator',
        autoDeleteSeconds: (c['message_auto_delete_time'] as int?) ?? 0,
        protectedContent: c['has_protected_content'] == true,
      );
    } on TdError catch (e) {
      return ChannelFacts(role: role, found: false, error: e.message);
    }
  }

  Future<bool> _mirrorCanReadVault(ChatPair pair) async {
    try {
      final me = await mirror.client.send({'@type': 'getMe'});
      final m = await mirror.client.send({
        '@type': 'getChatMember',
        'chat_id': pair.vault,
        'member_id': {'@type': 'messageSenderUser', 'user_id': me['id']},
      });
      final t = (m['status'] as Map?)?['@type'];
      return t == 'chatMemberStatusMember' ||
          t == 'chatMemberStatusAdministrator' ||
          t == 'chatMemberStatusCreator';
    } on TdError {
      return false;
    }
  }

  Future<bool?> _twoStep(AccountController who) async {
    try {
      final r = await who.client.send({'@type': 'getPasswordState'});
      return r['has_password'] == true;
    } on TdError {
      return null;
    }
  }

  Future<int?> _deviceCount(AccountController who) async {
    try {
      final r = await who.client.send({'@type': 'getActiveSessions'});
      return (r['sessions'] as List?)?.length;
    } on TdError {
      return null;
    }
  }

  bool get _hasActiveUploads => running ||
      queue.any((i) =>
          !i.cancelled && i.status != ItemStatus.done && i.status != ItemStatus.failed);

  /// Reads everything the health check needs. Some of it asks Telegram, so it
  /// takes a few seconds; it never changes anything.
  /// The automatic check: every copy is still in Telegram, a few files are
  /// restored and verified, and the usual "Check my drive" list is looked at.
  Future<HealthReport> runHealthCheck({void Function(String)? progress}) async {
    progress?.call('Checking that every copy is still in Telegram…');
    final verify = await verifyBackups();
    var passed = 0, failed = 0;
    if (liveEntries.isNotEmpty) {
      progress?.call('Restoring a few files to prove they open…');
      final checks = await runRestoreTest(count: 3, onUpdate: (_) {});
      final summary = summarizeRestore(checks);
      passed = summary.passed;
      failed = summary.failed;
    }
    final items = evaluateCheckup(await gatherCheckFacts());
    final report = HealthReport(
      at: DateTime.now(),
      attention: items.where((i) => i.needsAttention).length,
      backupsClean: verify.clean,
      partsChecked: verify.checked,
      restorePassed: passed,
      restoreFailed: failed,
      files: completeCount,
    );
    state.ui['lastAutoCheck'] = report.at.toUtc().toIso8601String();
    state.ui['lastAutoCheckOk'] = '${report.healthy}';
    state.ui['lastAutoCheckText'] = '${report.headline}. ${report.detail}';
    await state.save();
    notifyListeners();
    return report;
  }

  Future<CheckFacts> gatherCheckFacts() async {
    final pair = chatsOf('main');
    final withMirror = mirrorReady && pair != null && pair.mirror != 0;
    final results = await Future.wait<Object?>([
      pair == null
          ? Future.value(const ChannelFacts(role: 'vault', found: false))
          : _channelFacts(vault, pair.vault, 'vault'),
      withMirror ? _channelFacts(mirror, pair.mirror, 'mirror') : Future.value(null),
      withMirror ? _mirrorCanReadVault(pair) : Future.value(true),
      _twoStep(vault),
      withMirror ? _twoStep(mirror) : Future.value(null),
      _deviceCount(vault),
    ]);
    final now = DateTime.now().toUtc();
    final expiring = trashed.where((e) {
      final t = DateTime.tryParse(e.trashedAt ?? '');
      return t != null && now.difference(t).inDays >= 25;
    }).length;
    final notMirrored = withMirror
        ? state.entries
            .where((e) =>
                e.complete &&
                (e.mirrorMsgIds.length < e.vaultMsgIds.length ||
                    e.mirrorMsgIds.contains(0)))
            .length
        : 0;
    final missing = liveEntries
        .where((e) =>
            isImageName(e.name) &&
            e.size <= 40 * _mib &&
            !_hasThumbOnDisk(e) &&
            (!e.encrypted || crypto != null))
        .length;
    return CheckFacts(
      vault: results[0] as ChannelFacts,
      mirror: results[1] as ChannelFacts?,
      mirrorCanRead: results[2] as bool,
      unfinished: _hasActiveUploads
          ? 0
          : state.entries.where((e) => !e.complete).length,
      notMirrored: notMirrored,
      missingPreviews: missing,
      trashExpiring: expiring,
      hasEncryption: hasEncryption,
      encryptionLocked: hasEncryption && crypto == null,
      recoveryKeySaved: state.ui['recoveryKeySaved'] == 'true',
      vaultTwoStep: results[3] as bool?,
      mirrorTwoStep: results[4] as bool?,
      lastVerify: DateTime.tryParse(state.ui['lastVerify'] ?? ''),
      lastVerifyClean: state.ui['lastVerifyClean'] != 'false',
      lastRestoreTest: DateTime.tryParse(state.ui['lastRestoreTest'] ?? ''),
      lastRestoreClean: state.ui['lastRestoreClean'] != 'false',
      recoveryKeyTested: state.ui['recoveryKeyTested'] != null,
      pendingIndexChanges: _indexDirty,
      signedInDevices: results[5] as int?,
      now: now,
    );
  }

  /// Removes files whose upload never finished, with their stored parts.
  Future<void> discardUnfinished() async {
    if (_hasActiveUploads) return;
    final ids = [for (final e in state.entries) if (!e.complete) e.id];
    if (ids.isNotEmpty) await deleteEntries(ids, confirmedMass: true);
  }

  /// Runs the fix behind a button on the health screen. Returns a short
  /// message to show.
  Future<String> applyCheckFix(String fixId) async {
    final parts = fixId.split(':');
    final kind = parts.first;
    final role = parts.length > 1 ? parts[1] : '';
    final pair = chatsOf('main');
    AccountController? who;
    int? chat;
    if (pair != null && role.isNotEmpty) {
      who = role == 'vault' ? vault : mirror;
      chat = role == 'vault' ? pair.vault : pair.mirror;
    }
    try {
      switch (kind) {
        case 'public':
          final c = await who!.client.send({'@type': 'getChat', 'chat_id': chat});
          final id = ((c['type'] as Map)['supergroup_id']);
          await who.client
              .send({'@type': 'setSupergroupUsername', 'supergroup_id': id, 'username': ''});
          return 'The $role channel is private again';
        case 'autodelete':
          await who!.client.send({
            '@type': 'setChatMessageAutoDeleteTime',
            'chat_id': chat,
            'message_auto_delete_time': 0,
          });
          return 'The timer on the $role channel is off';
        case 'protected':
          await who!.client.send({
            '@type': 'toggleChatHasProtectedContent',
            'chat_id': chat,
            'has_protected_content': false,
          });
          return 'Saving is allowed again in the $role channel';
        case 'mirror-sync':
          await syncMirror();
          return status;
        case 'verify':
          final report = await verifyBackups();
          return report.clean
              ? 'Every part was found'
              : 'Some copies are missing. Open "Verify backups" to repair.';
        case 'previews':
          await buildThumbnails();
          return 'Previews are ready';
        case 'trash-restore':
          final now = DateTime.now().toUtc();
          final ids = [
            for (final e in trashed)
              if ((DateTime.tryParse(e.trashedAt ?? '') ?? now).isBefore(
                  now.subtract(const Duration(days: 25))))
                e.id,
          ];
          await restoreFromTrash(ids);
          return '${ids.length} files are back';
        case 'recovery-key':
          setUi('recoveryKeySaved', 'true');
          return 'Noted. Keep it somewhere safe.';
        case 'sync':
          return await syncIndex();
        case 'unfinished':
          await discardUnfinished();
          return 'Leftovers cleared';
      }
    } on TdError catch (e) {
      return 'That did not work: ${e.message}';
    }
    return 'Nothing to do';
  }

  // ---- Restore test ----------------------------------------------------------

  String? get lastRestoreSummary => state.ui['lastRestoreSummary'];

  Future<String> _downloadFrom(DriveEntry e, int i, String source) {
    final pair = chatsOf(e.channel);
    if (pair == null) throw TdError(404, 'The channel is not known');
    if (source == 'vault') {
      return _downloadMessageFile(vault, pair.vault, e.vaultMsgIds[i], fresh: true);
    }
    return _downloadMessageFile(mirror, pair.mirror, e.mirrorMsgIds[i], fresh: true);
  }

  /// Downloads one copy of one file again and checks it. Small files are
  /// rebuilt completely and compared with their checksum; big ones have one
  /// part checked.
  Future<void> _restoreOne(RestoreCheck c) async {
    final e = c.entry;
    final have = c.source == 'vault' ? e.vaultMsgIds : e.mirrorMsgIds;
    if (have.length < e.parts || have.take(e.parts).contains(0)) {
      c.result = RestoreResult.missing;
      c.detail = 'This copy has no record of every part.';
      return;
    }
    if (e.encrypted && crypto == null) {
      c.result = RestoreResult.skipped;
      c.detail = 'Unlock encryption to test encrypted files.';
      return;
    }
    final tmp = await getTemporaryDirectory();
    final out = File(p.join(tmp.path, 'gdrt-${e.id}-${c.source}'));
    IOSink? sink;
    try {
      if (e.size <= fullCheckLimit) {
        sink = out.openWrite();
        for (var i = 0; i < e.parts; i++) {
          final local = File(await _downloadFrom(e, i, c.source));
          c.bytes += await local.length();
          if (e.encrypted) {
            await crypto!.decryptPart(local, sink);
          } else {
            await sink.addStream(local.openRead());
          }
        }
        await sink.close();
        sink = null;
        final digest = (await sha256.bind(out.openRead()).first).toString();
        if (digest == e.sha256) {
          c.result = RestoreResult.ok;
          c.detail = 'Rebuilt and matches its checksum.';
        } else {
          c.result = RestoreResult.mismatch;
          c.detail = 'The rebuilt file is different from what was stored.';
        }
      } else {
        // Too big to download whole: one random part.
        final i = Random().nextInt(e.parts);
        final partLength = e.parts == 1 ? e.size : min(partSize, e.size - i * partSize);
        final local = File(await _downloadFrom(e, i, c.source));
        c.bytes += await local.length();
        int got;
        if (e.encrypted) {
          sink = out.openWrite();
          got = await crypto!.decryptPart(local, sink);
          await sink.close();
          sink = null;
        } else {
          got = await local.length();
        }
        if (got == partLength) {
          c.result = RestoreResult.okPartial;
          c.detail = 'Part ${i + 1} of ${e.parts} checked'
              '${e.encrypted ? ' and decrypted' : ''}.';
        } else {
          c.result = RestoreResult.mismatch;
          c.detail = 'Part ${i + 1} has the wrong size.';
        }
      }
    } on FormatException {
      c.result = RestoreResult.mismatch;
      c.detail = 'The data is damaged or was changed.';
    } on TdError catch (err) {
      final gone = err.code == 404 ||
          err.message.toLowerCase().contains('not found') ||
          err.message.contains('MESSAGE_ID_INVALID');
      c.result = gone ? RestoreResult.missing : RestoreResult.error;
      c.detail = gone ? 'The file is no longer in this copy.' : err.message;
    } on FileSystemException catch (err) {
      c.result = RestoreResult.error;
      c.detail = err.message;
    } finally {
      await sink?.close();
      if (await out.exists()) await out.delete();
    }
  }

  /// Picks a sample of your files and restores each from the vault and from
  /// the mirror, checking the result. Changes nothing. [onUpdate] is called as
  /// each copy finishes. Stop it by making [cancelled] return true.
  Future<List<RestoreCheck>> runRestoreTest({
    int count = 5,
    required void Function(List<RestoreCheck>) onUpdate,
    bool Function()? cancelled,
  }) async {
    final random = Random();
    final sample = pickSample(
      liveEntries.toList(),
      count,
      random: random,
      includeEncrypted: crypto != null,
    );
    final sources = ['vault', if (mirrorReady) 'mirror'];

    int planned(DriveEntry e) {
      final per = e.size <= fullCheckLimit ? e.size : min(partSize, e.size);
      return per * sources.length;
    }

    // Keep the download within the budget.
    var total = sample.fold<int>(0, (a, e) => a + planned(e));
    while (sample.length > 1 && total > restoreTestBudget) {
      total -= planned(sample.removeLast());
    }

    final checks = <RestoreCheck>[
      for (final e in sample)
        for (final s in sources) RestoreCheck(entry: e, source: s),
    ];
    // Say so plainly when encrypted files could not be part of the test.
    if (hasEncryption && crypto == null) {
      final locked = state.entries.where((e) => e.complete && e.encrypted).firstOrNull;
      if (locked != null) {
        checks.add(RestoreCheck(entry: locked, source: 'vault')
          ..result = RestoreResult.skipped
          ..detail = 'Encrypted files were left out because encryption is locked.');
      }
    }
    onUpdate(checks);
    for (final c in checks) {
      if (c.done) continue;
      if (cancelled?.call() == true) {
        c.result = RestoreResult.skipped;
        c.detail = 'Stopped.';
        continue;
      }
      await _restoreOne(c);
      onUpdate(checks);
      // Gentle on Telegram: a short pause between downloads.
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }

    final summary = summarizeRestore(checks);
    if (summary.passed + summary.failed > 0) {
      state.ui['lastRestoreTest'] = DateTime.now().toUtc().toIso8601String();
      state.ui['lastRestoreClean'] = '${summary.clean}';
      state.ui['lastRestoreSummary'] =
          '${summary.passed} passed, ${summary.failed} failed';
      await state.save();
      notifyListeners();
    }
    return checks;
  }

  /// Does this recovery key really open the encryption? Checks it against the
  /// stored keys without changing anything.
  Future<bool> testRecoveryKey(String key) async {
    final bundle = state.keyBundle;
    if (bundle == null) return false;
    try {
      final vaultKeys = await CryptoVault.unlockWithRecoveryKey(bundle, key);
      final same =
          crypto == null || listEquals(vaultKeys.masterKeyBytes, crypto!.masterKeyBytes);
      if (same) {
        state.ui['recoveryKeySaved'] = 'true';
        state.ui['recoveryKeyTested'] = DateTime.now().toUtc().toIso8601String();
        await state.save();
        notifyListeners();
      }
      return same;
    } on WrongPassphrase {
      return false;
    }
  }

  Future<bool> testPassphrase(String passphrase) async {
    final bundle = state.keyBundle;
    if (bundle == null) return false;
    try {
      final vaultKeys = await CryptoVault.unlockWithPassphrase(bundle, passphrase);
      return crypto == null || listEquals(vaultKeys.masterKeyBytes, crypto!.masterKeyBytes);
    } on WrongPassphrase {
      return false;
    }
  }

  // ---- File versions ------------------------------------------------------

  /// How many earlier versions of a file are kept.
  int get maxVersions =>
      (int.tryParse(state.ui['maxVersions'] ?? '') ?? ver.defaultKeepVersions)
          .clamp(1, 20);

  /// Every stored version of a file, current one first.
  List<DriveEntry> versionsOfEntry(DriveEntry e) => ver.versionsOf(state, e);

  /// A finished upload that replaces a file of the same name keeps the old
  /// one as an earlier version, and trims the oldest beyond the limit.
  Future<void> _keepAsVersion(DriveEntry fresh) async {
    final replaced = ver.linkVersion(state, fresh);
    if (replaced == null) return;
    await state.save();
    final drop = ver.versionsToPrune(state, fresh.lineage, maxVersions);
    if (drop.isNotEmpty) await deleteEntries(drop, confirmedMass: true);
    _scheduleIndex();
    notifyListeners();
  }

  /// Brings an earlier version back as the current file. The version it
  /// replaces is kept, so this never loses anything.
  Future<void> restoreVersion(String versionId) async {
    if (!ver.restoreVersion(state, versionId)) return;
    final chosen = state.entries.firstWhere((e) => e.id == versionId);
    final drop = ver.versionsToPrune(state, chosen.lineage, maxVersions);
    if (drop.isNotEmpty) await deleteEntries(drop, confirmedMass: true);
    await _changed();
  }

  /// Deletes one earlier version for good (never the current file).
  Future<void> deleteVersion(String versionId) async {
    final match = state.entries.where((e) => e.id == versionId);
    if (match.isEmpty || match.first.supersededAt == null) {
      throw TdError(0, 'Only an earlier version can be deleted here');
    }
    await deleteEntries([versionId], confirmedMass: true);
  }

  // ---- Trash ---------------------------------------------------------------

  /// Moves files to the Trash. Nothing is removed from Telegram yet.
  Future<void> trashEntries(Iterable<String> ids) async {
    final wanted = ids.toSet();
    final now = DateTime.now().toUtc().toIso8601String();
    final moved = <String>[];
    for (final e in state.entries.where((e) => wanted.contains(e.id))) {
      e.trashedAt = now;
      e.touch();
      moved.add(e.id);
    }
    if (moved.length >= 10) lastBulkTrash = BulkTrash(moved);
    await _changed();
  }

  Future<void> restoreFromTrash(Iterable<String> ids) async {
    final wanted = ids.toSet();
    for (final e in state.entries.where((e) => wanted.contains(e.id))) {
      e.trashedAt = null;
      e.touch();
    }
    await _changed();
  }

  Future<void> emptyTrash({bool confirmedMass = false}) =>
      deleteEntries([for (final e in trashed) e.id], confirmedMass: confirmedMass);

  /// Deletes for good whatever has been in the Trash for [days] days.
  Future<void> purgeOldTrash({int days = 30}) async {
    final limit = DateTime.now().toUtc().subtract(Duration(days: days));
    final old = [
      for (final e in trashed)
        if (DateTime.parse(e.trashedAt!).isBefore(limit)) e.id,
    ];
    if (old.isEmpty) {
      purgeHeld = 0;
      return;
    }
    // Never wipe out a large share of the library on its own: wait for the
    // person to look at it.
    if (holdAutoPurge(count: old.length, total: completeCount)) {
      purgeHeld = old.length;
      notifyListeners();
      return;
    }
    purgeHeld = 0;
    await deleteEntries(old, confirmedMass: true);
  }

  /// Old files the automatic clean-up refused to remove by itself.
  int purgeHeld = 0;

  /// The last big move to the Trash, so the app can offer Undo.
  BulkTrash? lastBulkTrash;

  Future<void> undoBulkTrash() async {
    final last = lastBulkTrash;
    if (last == null) return;
    lastBulkTrash = null;
    await restoreFromTrash(last.ids);
  }

  // ---- Checking the backups ------------------------------------------------

  /// Which messages still exist? Telegram answers null for the missing ones.
  Future<List<bool>> _messagesExist(
    AccountController who,
    int chat,
    List<int> ids,
  ) async {
    final out = List<bool>.filled(ids.length, false);
    final real = [
      for (var i = 0; i < ids.length; i++)
        if (ids[i] > 0) i,
    ];
    for (var from = 0; from < real.length; from += 100) {
      final slice = real.skip(from).take(100).toList();
      final r = await who.client.send({
        '@type': 'getMessages',
        'chat_id': chat,
        'message_ids': [for (final i in slice) ids[i]],
      });
      final messages = (r['messages'] as List);
      for (var k = 0; k < slice.length; k++) {
        out[slice[k]] = k < messages.length && messages[k] != null;
      }
    }
    return out;
  }

  /// Checks that every part of every file is still in the vault and the
  /// mirror.
  Future<VerifyReport> verifyBackups() async {
    final report = VerifyReport();
    final byChannel = <String, List<(DriveEntry, int)>>{};
    for (final e in state.entries.where((e) => e.complete)) {
      for (var i = 0; i < e.vaultMsgIds.length; i++) {
        (byChannel[e.channel] ??= []).add((e, i));
      }
    }
    final total = byChannel.values.fold<int>(0, (a, b) => a + b.length);
    var done = 0;
    for (final MapEntry(key: channel, value: parts) in byChannel.entries) {
      final pair = chatsOf(channel);
      if (pair == null) continue;
      for (var from = 0; from < parts.length; from += 100) {
        final slice = parts.skip(from).take(100).toList();
        final vaultOk = await _messagesExist(
          vault,
          pair.vault,
          [for (final (e, i) in slice) e.vaultMsgIds[i]],
        );
        final mirrorOk = !mirrorReady || pair.mirror == 0
            ? List<bool>.filled(slice.length, true)
            : await _messagesExist(
                mirror,
                pair.mirror,
                [
                  for (final (e, i) in slice)
                    i < e.mirrorMsgIds.length ? e.mirrorMsgIds[i] : 0,
                ],
              );
        for (var k = 0; k < slice.length; k++) {
          final (e, i) = slice[k];
          if (!vaultOk[k]) report.missingVault.add(VerifyProblem(e, i));
          if (!mirrorOk[k]) report.missingMirror.add(VerifyProblem(e, i));
        }
        done += slice.length;
        report.checked = done;
        _say('Checking backups: $done of $total parts');
        // Gentle on Telegram: a short pause between batches.
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
    report.checked = total;
    _say(report.clean ? 'All backups are intact' : 'Some copies are missing');
    state.ui['lastVerify'] = DateTime.now().toUtc().toIso8601String();
    state.ui['lastVerifyClean'] = '${report.clean}';
    await state.save();
    return report;
  }

  /// Asks Telegram right now whether every part of each file is still in
  /// the vault, and in the mirror when there is one. Returns the ids of the
  /// files that are safe. A file that cannot be checked is not safe.
  Future<Set<String>> confirmSafeCopies(Iterable<DriveEntry> entries) async {
    final safe = <String>{};
    final byChannel = <String, List<DriveEntry>>{};
    for (final e in entries) {
      if (!e.complete || e.vaultMsgIds.length < e.parts) continue;
      if (mirrorReady && e.mirrorMsgIds.length < e.parts) continue;
      (byChannel[e.channel] ??= []).add(e);
    }
    for (final MapEntry(key: channel, value: list) in byChannel.entries) {
      final pair = chatsOf(channel);
      if (pair == null) continue;
      final bad = <String>{};
      for (var from = 0; from < list.length; from += 50) {
        final slice = list.skip(from).take(50).toList();
        final ids = <int>[];
        final owner = <DriveEntry>[];
        for (final e in slice) {
          for (var i = 0; i < e.parts; i++) {
            ids.add(e.vaultMsgIds[i]);
            owner.add(e);
          }
        }
        final vaultOk = await _messagesExist(vault, pair.vault, ids);
        for (var k = 0; k < ids.length; k++) {
          if (!vaultOk[k]) bad.add(owner[k].id);
        }
        if (mirrorReady && pair.mirror != 0) {
          final mids = <int>[
            for (final e in slice)
              for (var i = 0; i < e.parts; i++) e.mirrorMsgIds[i],
          ];
          final mirrorOk = await _messagesExist(mirror, pair.mirror, mids);
          for (var k = 0; k < mids.length; k++) {
            if (!mirrorOk[k]) bad.add(owner[k].id);
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      for (final e in list) {
        if (!bad.contains(e.id)) safe.add(e.id);
      }
    }
    return safe;
  }

  /// Copies parts that are missing in the mirror again from the vault.
  /// Returns how many were restored.
  Future<int> repairMirror(VerifyReport report) async {
    var fixed = 0;
    final lost = {
      for (final m in report.missingVault) '${m.entry.id}:${m.part}',
    };
    for (final problem in report.missingMirror) {
      // A part missing in both places cannot be copied from anywhere.
      if (lost.contains('${problem.entry.id}:${problem.part}')) continue;
      final e = problem.entry;
      final pair = chatsOf(e.channel);
      if (pair == null) continue;
      try {
        final id = await _forward(e.vaultMsgIds[problem.part], pair);
        while (e.mirrorMsgIds.length <= problem.part) {
          e.mirrorMsgIds.add(0);
        }
        e.mirrorMsgIds[problem.part] = id;
        fixed++;
        await state.save();
        await Future<void>.delayed(Duration(seconds: 2 + _random.nextInt(4)));
      } on TdError {
        continue;
      }
    }
    if (fixed > 0) await _changed();
    return fixed;
  }

  /// A file confirmed gone from the vault can't be copied back from
  /// anywhere: clears its record so the same file, offered again, is
  /// uploaded afresh instead of being skipped as "already stored".
  Future<int> markVaultMissingForReupload(VerifyReport report) async {
    final ids = {for (final m in report.missingVault) m.entry.id};
    var marked = 0;
    for (final e in state.entries) {
      if (!ids.contains(e.id)) continue;
      e.vaultMsgIds.clear();
      e.mirrorMsgIds.clear();
      e.complete = false;
      e.inFlightVault = null;
      e.inFlightMirror = null;
      marked++;
    }
    if (marked > 0) await state.save();
    return marked;
  }

  /// Moves a folder's files to the Trash and removes the folder.
  Future<void> trashFolder(String path) async {
    final c = cleanPath(path);
    final now = DateTime.now().toUtc().toIso8601String();
    final moved = <String>[];
    for (final e in liveEntries.where((e) {
      final f = cleanPath(e.folder);
      return f == c || f.startsWith('$c/');
    })) {
      e.trashedAt = now;
      e.touch();
      moved.add(e.id);
    }
    if (moved.length >= 10) lastBulkTrash = BulkTrash(moved);
    state.folders.removeWhere((f) => f == c || f.startsWith('$c/'));
    await _changed();
  }

  /// Removes an empty folder.
  Future<void> deleteFolder(String path) async {
    final clean = cleanPath(path);
    final busy = state.entries.any((e) =>
        e.complete &&
        (cleanPath(e.folder) == clean || cleanPath(e.folder).startsWith('$clean/')));
    if (busy) throw TdError(0, 'The folder is not empty');
    state.folders.removeWhere((f) => f == clean || f.startsWith('$clean/'));
    await _changed();
  }

  // ---- Encryption --------------------------------------------------------

  /// Creates the master key. Returns the recovery key: show it once.
  Future<String> setUpEncryption(String passphrase) async {
    final (vaultKeys, recovery) = await CryptoVault.create(passphrase);
    crypto = vaultKeys;
    state.keyBundle = vaultKeys.bundle;
    await state.save();
    await _remember(vaultKeys);
    encryptNew = true;
    notifyListeners();
    if (isSetUp) {
      try {
        await _publishIndex();
      } catch (_) {
        // Published with the next upload instead.
      }
    }
    return recovery;
  }

  Future<void> unlock(String secret, {bool recoveryKey = false}) async {
    final bundle = state.keyBundle!;
    crypto = recoveryKey
        ? await CryptoVault.unlockWithRecoveryKey(bundle, secret)
        : await CryptoVault.unlockWithPassphrase(bundle, secret);
    await _remember(crypto!);
    encryptNew = true;
    _thumbMissing.clear();
    notifyListeners();
    unawaited(buildThumbnails());
  }

  Future<void> lock() async {
    crypto = null;
    // Forget everything decrypted: previews in memory and cached full files
    // of encrypted entries.
    for (final e in state.entries.where((e) => e.encrypted)) {
      _thumbLru.remove(e.id);
      _previewLru.remove(e.id);
      final cached =
          File(p.join(_previewDir.path, '${e.id}${p.extension(e.name)}'));
      if (await cached.exists()) await cached.delete();
    }
    encryptNew = false;
    await _secure.delete(key: 'master_key');
    notifyListeners();
  }

  void setEncryptNew(bool value) {
    encryptNew = value;
    notifyListeners();
  }

  Future<void> _remember(CryptoVault v) =>
      _secure.write(key: 'master_key', value: base64.encode(v.masterKeyBytes));

  // ---- Restore -----------------------------------------------------------

  /// Downloads a file's parts (from the vault, or the mirror if the vault
  /// copy is gone), decrypts them if needed, and checks the checksum.
  Future<String> restore(DriveEntry e, String destDir) async {
    if (e.encrypted && crypto == null) {
      throw TdError(0, 'Unlock encryption first');
    }
    final dir = Directory(p.join(destDir, e.folder));
    await dir.create(recursive: true);
    var target = File(p.join(dir.path, e.name));
    for (var n = 1; await target.exists(); n++) {
      target = File(p.join(dir.path, '${p.basenameWithoutExtension(e.name)} ($n)${p.extension(e.name)}'));
    }
    await _materialize(e, target);
    return target.path;
  }

  /// Saves a file to [target] for an offline copy: downloaded, decrypted
  /// and checked against its checksum. Telegram's temporary copy on this
  /// device is removed as it goes, so a big export does not fill the disk
  /// twice.
  Future<void> exportEntryTo(DriveEntry e, File target) async {
    if (e.encrypted && crypto == null) {
      throw TdError(0, 'Unlock encryption first');
    }
    await _materialize(e, target, release: true);
  }

  /// Removes this device's temporary copy of one part from TDLib's storage.
  Future<void> _forgetPart(DriveEntry e, int i) async {
    final pair = chatsOf(e.channel);
    if (pair == null) return;
    final sources = <(AccountController, int, int)>[
      (vault, pair.vault, e.vaultMsgIds[i]),
      if (i < e.mirrorMsgIds.length && e.mirrorMsgIds[i] > 0 && pair.mirror != 0)
        (mirror, pair.mirror, e.mirrorMsgIds[i]),
    ];
    for (final (who, chat, message) in sources) {
      try {
        final m = await who.client.send(
            {'@type': 'getMessage', 'chat_id': chat, 'message_id': message});
        final doc = ((m['content'] as Map)['document'] as Map)['document'] as Map;
        await who.client.send({'@type': 'deleteFile', 'file_id': doc['id']});
      } catch (_) {
        // Not stored here, or already gone.
      }
    }
  }

  /// Downloads, decrypts and checks a file, writing it to [target].
  Future<void> _materialize(DriveEntry e, File target, {bool release = false}) async {
    final sink = target.openWrite();
    try {
      for (var i = 0; i < e.parts; i++) {
        final local = File(await _download(e, i));
        if (e.encrypted) {
          await crypto!.decryptPart(local, sink);
        } else {
          await sink.addStream(local.openRead());
        }
        if (release) await _forgetPart(e, i);
      }
    } catch (_) {
      await sink.close();
      if (await target.exists()) await target.delete();
      rethrow;
    }
    await sink.close();
    final digest = (await sha256.bind(target.openRead()).first).toString();
    if (digest != e.sha256) {
      await target.delete();
      throw TdError(0, 'Restored file does not match its checksum');
    }
  }

  // ---- Previews ------------------------------------------------------------

  /// Several thumbnails arrive close together; tell the screen once.
  void _scheduleNotify() {
    _notifyTimer ??= Timer(const Duration(milliseconds: 80), () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  void _put(Map<String, Uint8List> lru, String id, Uint8List bytes, int limit) {
    lru.remove(id);
    lru[id] = bytes;
    while (lru.length > limit) {
      lru.remove(lru.keys.first);
    }
  }

  File _thumbFile(DriveEntry e, {required bool sealed}) =>
      File(p.join(_thumbDir.path, '${e.id}.${sealed ? 'gdt' : 'jpg'}'));

  File _tierFile(DriveEntry e) => File(p.join(
      _previewDir.path, '${e.id}.pv.${e.encrypted ? 'gdp' : 'jpg'}'));

  bool _hasThumbOnDisk(DriveEntry e) =>
      _thumbFile(e, sealed: true).existsSync() ||
      _thumbFile(e, sealed: false).existsSync();

  /// The small picture of a file, if it is ready. Returns at once: when the
  /// picture is not in memory yet it is read in the background and the
  /// screen is refreshed when it arrives.
  Uint8List? thumbOf(DriveEntry e) {
    final hit = _thumbLru.remove(e.id);
    if (hit != null) {
      _thumbLru[e.id] = hit;
      return hit;
    }
    if (_thumbMissing.contains(e.id)) return null;
    if (e.encrypted && crypto == null) return null;
    if (_thumbPending.add(e.id)) unawaited(_loadThumb(e));
    return null;
  }

  Future<Uint8List?> _readThumbBytes(DriveEntry e) async {
    final sealed = _thumbFile(e, sealed: true);
    final plain = _thumbFile(e, sealed: false);
    if (e.encrypted) {
      if (crypto == null) return null;
      if (await sealed.exists()) {
        return crypto!.decryptBlob(await sealed.readAsBytes());
      }
      if (await plain.exists()) {
        // Left by an older version: seal it and remove the readable copy.
        final bytes = await plain.readAsBytes();
        await sealed.writeAsBytes(await crypto!.encryptBlob(bytes));
        await plain.delete();
        return bytes;
      }
      return null;
    }
    return await plain.exists() ? plain.readAsBytes() : null;
  }

  Future<void> _loadThumb(DriveEntry e) async {
    try {
      var bytes = await _readThumbBytes(e);
      if (bytes == null && e.thumbRef != null) {
        // Not on this device yet: fetch the pack that holds it.
        await _fillFromPack(e.thumbRef![0] as String);
        bytes = await _readThumbBytes(e);
      }
      if (bytes == null) {
        _thumbMissing.add(e.id);
      } else {
        if (e.aspect == null) {
          final size = jpegSize(bytes);
          if (size != null && size.$2 > 0) e.aspect = size.$1 / size.$2;
        }
        _put(_thumbLru, e.id, bytes, _thumbLimit);
      }
    } catch (_) {
      _thumbMissing.add(e.id);
    } finally {
      _thumbPending.remove(e.id);
      _scheduleNotify();
    }
  }

  /// Saves a ready thumbnail (sealed if the file is encrypted) and remembers
  /// its shape.
  Future<void> _storeThumb(DriveEntry e, Uint8List jpeg) async {
    if (e.encrypted) {
      if (crypto == null) return;
      await _thumbFile(e, sealed: true).writeAsBytes(await crypto!.encryptBlob(jpeg));
    } else {
      await _thumbFile(e, sealed: false).writeAsBytes(jpeg);
    }
    final size = jpegSize(jpeg);
    if (size != null && size.$2 > 0) e.aspect = size.$1 / size.$2;
    _thumbMissing.remove(e.id);
    _put(_thumbLru, e.id, jpeg, _thumbLimit);
    _scheduleNotify();
  }

  /// A picture from a video, made by the system's own video decoder (no
  /// extra tools are installed). Videos the system cannot read are skipped.
  Future<void> _makeVideoThumb(DriveEntry e, File source) async {
    if (e.encrypted && crypto == null) return;
    final tmp = await getTemporaryDirectory();
    final out = File(p.join(tmp.path, 'gdvt-${e.id}.jpg'));
    try {
      final ok = await FcNativeVideoThumbnail().saveThumbnailToFile(
        srcFile: source.path,
        destFile: out.path,
        width: 320,
        height: 320,
        format: 'jpeg',
        quality: 75,
      );
      if (ok && await out.exists()) {
        await _storeThumb(e, await out.readAsBytes());
      }
    } finally {
      if (await out.exists()) await out.delete();
    }
  }

  /// Previews for videos uploaded before this existed. Each video has to be
  /// downloaded once, so it only runs when asked, and skips very large ones.
  Future<String> buildVideoThumbnails({int maxMegabytes = 300}) async {
    if (_building) return 'Already working on previews';
    _building = true;
    var skipped = 0;
    var made = 0;
    try {
      final todo = state.entries.where((e) {
        if (!e.complete || e.supersededAt != null || !isVideoName(e.name) || _hasThumbOnDisk(e)) return false;
        if (e.encrypted && crypto == null) return false;
        if (e.size > maxMegabytes * _mib) {
          skipped++;
          return false;
        }
        return true;
      }).toList();
      var next = 0;
      var done = 0;
      Future<void> worker() async {
        while (next < todo.length) {
          final e = todo[next++];
          try {
            final file = await previewFile(e);
            await _makeVideoThumb(e, file);
            made++;
            // The downloaded copy is not kept.
            if (await file.exists()) await file.delete();
          } catch (_) {
            // Unsupported or unavailable: leave it with the generic icon.
          }
          previewStatus = 'Making video previews ${++done} of ${todo.length}';
          notifyListeners();
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }

      await Future.wait([for (var i = 0; i < 2; i++) worker()]);
      if (made > 0) {
        try {
          await flushThumbPacks(all: true);
        } catch (_) {}
      }
    } finally {
      _building = false;
      previewStatus = '';
      notifyListeners();
    }
    return skipped > 0
        ? 'Made $made video previews. $skipped over $maxMegabytes MB were skipped.'
        : 'Made $made video previews.';
  }

  /// Makes and saves the thumbnail and the preview of one picture.
  Future<void> _makeImages(DriveEntry e, File source) async {
    if (e.encrypted && crypto == null) return;
    final bytes = await source.readAsBytes();
    var set = await Isolate.run(() => _makeImageSet(bytes));
    if (set == null) {
      final converted = await _heicToJpegBytes(source);
      if (converted != null) {
        set = await Isolate.run(() => _makeImageSet(converted));
      }
    }
    if (set == null) return;
    if (e.encrypted) {
      await _thumbFile(e, sealed: true)
          .writeAsBytes(await crypto!.encryptBlob(set[0]));
      await _tierFile(e).writeAsBytes(await crypto!.encryptBlob(set[1]));
    } else {
      await _thumbFile(e, sealed: false).writeAsBytes(set[0]);
      await _tierFile(e).writeAsBytes(set[1]);
    }
    final size = jpegSize(set[0]);
    if (size != null && size.$2 > 0) e.aspect = size.$1 / size.$2;
    _thumbMissing.remove(e.id);
    _put(_thumbLru, e.id, set[0], _thumbLimit);
    _put(_previewLru, e.id, set[1], _previewLimit);
    _scheduleNotify();
  }

  /// Converts a photo to PNG bytes via the platform's own image codec, for
  /// whatever the `image` package cannot decode itself: HEIC/HEIF always,
  /// and on macOS/iOS also odd camera JPEG variants (progressive, CMYK, and
  /// the like) since ImageIO reads far more than just HEIC there.
  Future<Uint8List?> _heicToJpegBytes(File source) async {
    try {
      return await HeicNative.convertToBytes(source.path);
    } catch (_) {
      return null;
    }
  }

  /// A picture sized for the screen (up to 1600 px). Instant when it has
  /// been made before; otherwise the file is fetched once and shrunk.
  Future<Uint8List> previewBytes(DriveEntry e) async {
    final hit = _previewLru.remove(e.id);
    if (hit != null) {
      _previewLru[e.id] = hit;
      return hit;
    }
    if (e.encrypted && crypto == null) {
      throw TdError(0, 'Unlock encryption first');
    }
    Uint8List? bytes;
    final tier = _tierFile(e);
    if (await tier.exists()) {
      final raw = await tier.readAsBytes();
      bytes = e.encrypted ? await crypto!.decryptBlob(raw) : raw;
    } else {
      final original = await previewFile(e);
      await _makeImages(e, original);
      // No readable copy of an encrypted picture is left behind.
      if (e.encrypted && await original.exists()) await original.delete();
      bytes = _previewLru[e.id];
      if (bytes == null) throw TdError(0, 'This picture cannot be previewed');
    }
    _put(_previewLru, e.id, bytes, _previewLimit);
    return bytes;
  }

  /// Warms the cache for a picture the user is likely to open next.
  void prefetchPreview(DriveEntry e) {
    if (!isImageName(e.name) || _previewLru.containsKey(e.id)) return;
    unawaited(previewBytes(e).then((_) {}, onError: (_) {}));
  }

  /// Keeps the cache folder under its size budget, oldest files first.
  Future<void> _trimCache() async {
    try {
      final files = <File>[
        await for (final f in _previewDir.list())
          if (f is File) f,
      ];
      var total = 0;
      final sized = <(File, int, DateTime)>[];
      for (final f in files) {
        final stat = await f.stat();
        total += stat.size;
        sized.add((f, stat.size, stat.modified));
      }
      if (total <= _cacheBudget) return;
      sized.sort((a, b) => a.$3.compareTo(b.$3));
      for (final (file, size, _) in sized) {
        if (total <= _cacheBudget * 0.8) break;
        await file.delete();
        total -= size;
      }
    } catch (_) {
      // Trimming is best effort.
    }
  }

  /// The full file, kept in a local cache so it opens fast the next time.
  Future<File> previewFile(DriveEntry e) async {
    if (e.encrypted && crypto == null) {
      throw TdError(0, 'Unlock encryption first');
    }
    final target = File(p.join(_previewDir.path, '${e.id}${p.extension(e.name)}'));
    if (await target.exists() && await target.length() == e.size) return target;
    await _materialize(e, target);
    return target;
  }

  /// Makes previews for pictures that do not have them yet, three at a time.
  Future<void> buildThumbnails() async {
    if (_building) return;
    _building = true;
    try {
      final todo = state.entries
          .where((e) =>
              e.complete &&
              e.supersededAt == null &&
              isImageName(e.name) &&
              e.size <= 40 * _mib &&
              !_hasThumbOnDisk(e) &&
              (!e.encrypted || crypto != null))
          .toList();
      var next = 0;
      var done = 0;
      Future<void> worker() async {
        while (next < todo.length) {
          final e = todo[next++];
          try {
            final file = await previewFile(e);
            await _makeImages(e, file);
            // Do not leave a readable copy of an encrypted picture behind.
            if (e.encrypted && await file.exists()) await file.delete();
          } catch (_) {
            // Skip what cannot be fetched now.
          }
          await Future<void>.delayed(const Duration(milliseconds: 300));
          previewStatus = 'Making previews ${++done} of ${todo.length}';
          notifyListeners();
        }
      }

      await Future.wait([for (var i = 0; i < 3; i++) worker()]);
      if (done > 0) {
        try {
          await flushThumbPacks(all: true);
        } catch (_) {
          // Packed next time.
        }
      }
    } finally {
      _building = false;
      previewStatus = '';
      notifyListeners();
    }
  }

  void setUi(String key, String value) {
    state.ui[key] = value;
    state.save();
    notifyListeners();
  }

  /// Downloads the file attached to a message and returns its local path.
  final _downloadGate = _Gate(2);

  Future<String> _downloadMessageFile(
    AccountController who,
    int chat,
    int message, {
    bool fresh = false,
  }) =>
      _downloadGate.run(() => _downloadNow(who, chat, message, fresh: fresh));

  Future<String> _downloadNow(
    AccountController who,
    int chat,
    int message, {
    bool fresh = false,
  }) async {
    final m = await who.client.send({
      '@type': 'getMessage',
      'chat_id': chat,
      'message_id': message,
    });
    final doc = (m['content'] as Map)['document'] as Map;
    if (fresh) {
      // Forget any copy kept on this device, so what is read below really
      // comes from Telegram.
      try {
        await who.client.send({'@type': 'deleteFile', 'file_id': (doc['document'] as Map)['id']});
      } on TdError {
        // Nothing was stored locally.
      }
    }
    final f = await who.client.send({
      '@type': 'downloadFile',
      'file_id': (doc['document'] as Map)['id'],
      'priority': 16,
      'offset': 0,
      'limit': 0,
      'synchronous': true,
    });
    final local = f['local'] as Map;
    if (local['is_downloading_completed'] == true &&
        '${local['path']}'.isNotEmpty) {
      return local['path'] as String;
    }
    throw TdError(0, 'The download did not finish');
  }

  Future<String> _download(DriveEntry e, int i) async {
    final kept = _offline?.readablePart(e, i);
    if (kept != null) return kept.path;
    final pair = chatsOf(e.channel)!;
    final sources = <(AccountController, int, int)>[
      (vault, pair.vault, e.vaultMsgIds[i]),
      if (i < e.mirrorMsgIds.length) (mirror, pair.mirror, e.mirrorMsgIds[i]),
    ];
    TdError? last;
    for (final (who, chat, message) in sources) {
      try {
        return await _downloadMessageFile(who, chat, message);
      } on TdError catch (err) {
        last = err; // try the other copy
      }
    }
    throw last ?? TdError(0, 'Could not download part ${i + 1}');
  }

  // ---- Reading while downloading -------------------------------------------

  final _streams = <String, _PartStream>{};

  /// A reader for one part of a file: the vault's copy, or the mirror's if
  /// the vault's cannot be reached.
  Future<_PartReader> _openPart(DriveEntry e, int i) async {
    final kept = _offline?.readablePart(e, i);
    if (kept != null) return _LocalPart(kept);
    final pair = chatsOf(e.channel)!;
    final tries = <(AccountController, int, int)>[
      (vault, pair.vault, e.vaultMsgIds[i]),
      if (i < e.mirrorMsgIds.length && e.mirrorMsgIds[i] > 0 && pair.mirror != 0)
        (mirror, pair.mirror, e.mirrorMsgIds[i]),
    ];
    TdError? last;
    for (final (who, chat, message) in tries) {
      final key = '${who.id}:$chat:$message';
      final stream = _streams[key] ??= _PartStream(who, chat, message);
      try {
        await stream.start();
        // Keep only a few downloads open at once.
        while (_streams.length > 6) {
          final oldest = _streams.entries
              .reduce((a, b) => a.value.used.isBefore(b.value.used) ? a : b);
          if (oldest.key == key) break;
          _streams.remove(oldest.key);
          unawaited(oldest.value.dispose());
        }
        return stream;
      } on TdError catch (err) {
        last = err;
        _streams.remove(key);
        unawaited(stream.dispose());
      }
    }
    throw last ?? TdError(0, 'Part ${i + 1} is not available');
  }

  /// The bytes [start, end) of a file, decrypted, as they become available.
  /// Used by the virtual drive and for previews: the first bytes arrive as
  /// soon as they are downloaded, without waiting for the whole file.
  Stream<List<int>> openRead(DriveEntry e, int start, int end) async* {
    end = min(end, e.size);
    if (start >= end) return;
    if (e.encrypted && crypto == null) {
      throw TdError(0, 'Unlock encryption first');
    }
    var pos = start;
    while (pos < end) {
      final i = e.parts == 1 ? 0 : pos ~/ partSize;
      final partStart = e.parts == 1 ? 0 : i * partSize;
      final partLength =
          e.parts == 1 ? e.size : min(partSize, e.size - partStart);
      final from = pos - partStart;
      final to = min(end - partStart, partLength);
      final part = await _openPart(e, i);
      if (!e.encrypted) {
        for (var o = from; o < to; o += 4 * _mib) {
          final n = min(4 * _mib, to - o);
          await part.ensure(o + n);
          yield await part.read(o, n);
        }
      } else {
        final salt = base64.decode(e.salt);
        final lastChunk = CryptoVault.chunkCount(partLength) - 1;
        var chunk = from ~/ cryptoChunk;
        while (chunk * cryptoChunk < to) {
          // Four chunks (4 MiB) at a time.
          final last = min(chunk + 3, lastChunk);
          final int lo = CryptoVault.sealedChunkOffset(chunk);
          final int hi = CryptoVault.sealedChunkOffset(last) +
              min(cryptoChunk, partLength - last * cryptoChunk).toInt() +
              16;
          await part.ensure(hi);
          final plain = await crypto!.decryptChunks(
            fileSalt: salt,
            partIndex: i,
            partLength: partLength,
            firstChunk: chunk,
            sealed: await part.read(lo, hi - lo),
          );
          final base = chunk * cryptoChunk;
          final a = max(from, base) - base;
          final b = min(to, base + plain.length) - base;
          if (b > a) yield Uint8List.sublistView(plain, a, b);
          chunk = last + 1;
        }
      }
      pos = partStart + to;
    }
  }

  // ---- Thumbnail packs -----------------------------------------------------

  /// Bundles thumbnails that are only on this device into packs of up to 150,
  /// stored in the main channel (sealed when encryption is set up) and copied
  /// to the mirror. Another device then needs one download per 150 files.
  Future<void> flushThumbPacks({bool all = false}) async {
    final pair = chatsOf('main');
    if (pair == null || (hasEncryption && crypto == null)) return;
    final pending = state.entries
        .where((e) => e.complete && e.thumbRef == null && _hasThumbOnDisk(e))
        .toList();
    if (pending.isEmpty || (!all && pending.length < 40)) return;
    final tmp = await getTemporaryDirectory();
    for (var i = 0; i < pending.length; i += 150) {
      final batch = pending.skip(i).take(150).toList();
      final packId = 'p${DateTime.now().microsecondsSinceEpoch}';
      final builder = BytesBuilder();
      final refs = <DriveEntry, List<dynamic>>{};
      for (final e in batch) {
        final bytes = await _readThumbBytes(e);
        if (bytes == null) continue;
        refs[e] = [packId, builder.length, bytes.length];
        builder.add(bytes);
      }
      if (refs.isEmpty) continue;
      var payload = builder.toBytes();
      if (crypto != null) payload = await crypto!.encryptBlob(payload);
      final file = File(p.join(tmp.path, 'gdthumbs-$packId.bin'));
      await file.writeAsBytes(payload);
      try {
        final vaultId = await _withFloodWait(
          null,
          () => _sendDocument(vault, _vaultWaiter, pair.vault, file.path, 'gdpack1'),
        );
        final mirrorId = mirrorReady ? await _forward(vaultId, pair) : 0;
        state.packs[packId] = {'v': vaultId, 'm': mirrorId, 'e': crypto != null ? 1 : 0};
        refs.forEach((e, ref) => e.thumbRef = ref);
        await state.save();
      } finally {
        if (await file.exists()) await file.delete();
      }
      await Future<void>.delayed(Duration(seconds: 3 + _random.nextInt(5)));
    }
    await _publishIndex();
  }

  final _packBusy = <String, Future<void>>{};

  Future<void> _fillFromPack(String packId) =>
      _packBusy[packId] ??= _doFillFromPack(packId)
          .whenComplete(() => _packBusy.remove(packId));

  /// Downloads one pack and saves every thumbnail in it on this device.
  Future<void> _doFillFromPack(String packId) async {
    final pack = state.packs[packId];
    final pair = chatsOf('main');
    if (pack == null || pair == null) return;
    final sealed = pack['e'] == 1;
    if (sealed && crypto == null) return;
    Uint8List? raw;
    for (final (who, chat, message) in <(AccountController, int, int)>[
      (vault, pair.vault, pack['v']!),
      if ((pack['m'] ?? 0) != 0) (mirror, pair.mirror, pack['m']!),
    ]) {
      try {
        raw = await File(await _downloadMessageFile(who, chat, message)).readAsBytes();
        break;
      } on TdError {
        continue;
      }
    }
    if (raw == null) return;
    final data = sealed ? await crypto!.decryptBlob(raw) : raw;
    for (final e in state.entries
        .where((e) => e.thumbRef != null && e.thumbRef![0] == packId)) {
      if (_hasThumbOnDisk(e)) continue;
      final start = e.thumbRef![1] as int;
      final length = e.thumbRef![2] as int;
      final bytes = Uint8List.sublistView(data, start, start + length);
      if (e.encrypted) {
        if (crypto == null) continue;
        await _thumbFile(e, sealed: true).writeAsBytes(await crypto!.encryptBlob(bytes));
      } else {
        await _thumbFile(e, sealed: false).writeAsBytes(bytes);
      }
    }
  }

  // ---- Index -----------------------------------------------------------

  Future<int?> _pinnedId(AccountController who, int? chat) async {
    if (chat == null) return null;
    try {
      final m = await who.client.send({
        '@type': 'getChatPinnedMessage',
        'chat_id': chat,
      });
      return m['id'] as int?;
    } on TdError {
      return null;
    }
  }

  /// The pinned message of a channel: its id and caption.
  Future<(int, String)?> _pinnedMessage(AccountController who, int? chat) async {
    if (chat == null) return null;
    try {
      final m = await who.client.send({
        '@type': 'getChatPinnedMessage',
        'chat_id': chat,
      });
      final id = m['id'] as int?;
      if (id == null) return null;
      final caption = (((m['content'] as Map?)?['caption'] as Map?)?['text'] ?? '') as String;
      return (id, caption);
    } on TdError catch (e) {
      // 404: nothing is pinned. Anything else (offline, busy) is not "no index".
      if (e.code == 404 || e.code == 400) return null;
      rethrow;
    }
  }

  /// The updates listed in the vault's pinned index right now.
  List<int> _remoteUpdateIds = [];

  /// Reads one index file (the full one or an update) and merges it in.
  Future<(MergeResult, int)> _readIndexMessage(int chat, int id) async {
    final path = await _downloadMessageFile(vault, chat, id);
    final bytes = await File(path).readAsBytes();
    final decoded = await decodeIndexFile(bytes, crypto);
    if (state.keyBundle == null && decoded.header['keys'] != null) {
      state.keyBundle = (decoded.header['keys'] as Map).cast<String, dynamic>();
    }
    return (mergeIndex(state, decoded.index, partial: true), bytes.length);
  }

  /// Reads the index pinned in Telegram, and the small updates after it, and
  /// merges them into this device's. Returns null when there is nothing new.
  Future<MergeResult?> _pullRemoteIndex({bool force = false}) async {
    final chat = state.vaultChatId;
    if (chat == null) return null;
    final pinned = await _pinnedMessage(vault, chat);
    if (pinned == null) {
      _remotePinnedId = null;
      _remoteUpdateIds = [];
      return null;
    }
    final (id, caption) = pinned;
    _remotePinnedId = id;
    final updates = parseIndexCaption(caption);
    _remoteUpdateIds = updates;
    final snapshotChanged = force || id != state.indexVaultMsgId;
    final todo = [for (final u in updates) if (!state.appliedDeltas.contains(u)) u];
    _noteLostUpdates(snapshotChanged, updates);
    if (!snapshotChanged && todo.isEmpty) return null;
    final result = MergeResult();
    state.suppressPending = true;
    try {
      if (snapshotChanged) {
        final (r, size) = await _readIndexMessage(chat, id);
        result.changedLocal |= r.changedLocal;
        // A new full index has the older updates folded in.
        state.snapshotBytes = size;
        if (id != state.indexVaultMsgId) state.deltaBytes = 0;
        state.indexVaultMsgId = id;
      }
      for (final u in todo) {
        final (r, size) = await _readIndexMessage(chat, u);
        result.changedLocal |= r.changedLocal;
        state.appliedDeltas.add(u);
        state.deltaBytes += size;
      }
      state.appliedDeltas.removeWhere((u) => !updates.contains(u));
      if (result.changedLocal) await state.save();
    } finally {
      state.suppressPending = false;
    }
    result.remoteMissing = _hasUnpublished();
    return result;
  }

  /// Updates this device sent that are no longer listed: another device
  /// replaced the list at the same moment, so a full index is sent to be safe.
  void _noteLostUpdates(bool snapshotChanged, List<int> listed) {
    if (state.myDeltas.isEmpty) return;
    final lost = state.myDeltas.where((u) => !listed.contains(u)).toList();
    if (lost.isEmpty) return;
    state.myDeltas.removeAll(lost);
    state.needFullIndex = true;
  }

  bool _hasUnpublished() =>
      state.needFullIndex ||
      state.metaDirty ||
      state.pending.isNotEmpty ||
      state.deleted.length > state.publishedDeleted;

  /// Brings this device up to date with Telegram, and publishes anything the
  /// stored index is missing.
  Future<String> syncIndex() async {
    if (!isSetUp) return 'Not set up yet';
    try {
      _thumbMissing.clear();
      final result = await _pullRemoteIndex(force: true);
      if (result == null) {
        await _publishIndex();
        return 'Index published';
      }
      if (result.changedLocal) {
        notifyListeners();
        unawaited(buildThumbnails());
      }
      if (result.remoteMissing) await _publishIndex();
      return result.changedLocal ? 'Updated from Telegram' : 'Already up to date';
    } on NeedsUnlock {
      return 'Unlock encryption to sync';
    } on TdError catch (e) {
      return 'Sync failed: ${e.message}';
    } on FormatException {
      return 'Sync failed: the stored index could not be read';
    }
  }

  /// Finds the vault channel of an existing drive in this account.
  Future<int?> _findVaultChat() async {
    for (final list in const ['chatListMain', 'chatListArchive']) {
      for (var i = 0; i < 30; i++) {
        try {
          await vault.client.send({
            '@type': 'loadChats',
            'chat_list': {'@type': list},
            'limit': 100,
          });
        } on TdError catch (e) {
          if (e.code == 404) break; // everything is loaded
          rethrow;
        }
      }
      final chats = await vault.client.send({
        '@type': 'getChats',
        'chat_list': {'@type': list},
        'limit': 1000,
      });
      for (final id in (chats['chat_ids'] as List).cast<int>()) {
        final chat = await vault.client.send({'@type': 'getChat', 'chat_id': id});
        if (chat['title'] != 'GramDrive Vault') continue;
        final type = chat['type'] as Map;
        if (type['@type'] != 'chatTypeSupergroup' || type['is_channel'] != true) {
          continue;
        }
        try {
          final pinned = await vault.client
              .send({'@type': 'getChatPinnedMessage', 'chat_id': id});
          final caption =
              ((pinned['content'] as Map)['caption'] as Map?)?['text'] ?? '';
          if ('$caption'.startsWith('gdindex')) return id;
        } on TdError {
          continue;
        }
      }
    }
    return null;
  }

  /// For a new device: finds the existing drive in Telegram and rebuilds the
  /// folders, files and settings from the pinned index. Throws [NeedsUnlock]
  /// when the index is encrypted: unlock, then call this again.
  Future<void> recoverDrive() async {
    await load();
    if (isSetUp) throw TdError(0, 'This device already has a drive');
    _say('Looking for your drive…');
    final chat = await _findVaultChat();
    if (chat == null) {
      _say('Not set up yet');
      throw TdError(0, 'No GramDrive vault found in the Vault account');
    }
    final head = (await _pinnedMessage(vault, chat))!;
    final pinned = head.$1;
    final path = await _downloadMessageFile(vault, chat, pinned);
    final DecodedIndex decoded;
    try {
      decoded = await decodeIndexFile(await File(path).readAsBytes(), crypto);
    } on NeedsUnlock catch (e) {
      state.keyBundle = e.keyBundle;
      await state.save();
      _say('Unlock encryption to continue');
      notifyListeners();
      rethrow;
    }
    if (state.keyBundle == null && decoded.header['keys'] != null) {
      state.keyBundle = (decoded.header['keys'] as Map).cast<String, dynamic>();
    }
    state.suppressPending = true;
    try {
      mergeIndex(state, decoded.index);
      state.indexVaultMsgId = pinned;
      for (final u in parseIndexCaption(head.$2)) {
        await _readIndexMessage(chat, u);
        state.appliedDeltas.add(u);
      }
      state.indexMirrorMsgId = await _pinnedId(mirror, state.mirrorChatId);
      // Everything here came from Telegram, so there is nothing to send back.
      state.needFullIndex = false;
      state.pending.clear();
      state.publishedDeleted = state.deleted.length;
      await state.save();
    } finally {
      state.suppressPending = false;
    }
    _say('Ready');
    unawaited(buildThumbnails());
  }

  /// Stores the file index in both channels (pinned), so a new install can
  /// rebuild the drive from Telegram alone. Changes made on another device
  /// are merged in first, so none are lost.
  Timer? _indexTimer;
  bool _indexDirty = false;
  bool _publishRunning = false;

  /// Publishes the index once, never two at the same time. A change that
  /// arrives meanwhile is published right after.
  Future<void> _publishIndex() async {
    if (_publishRunning) {
      _indexDirty = true;
      return;
    }
    _publishRunning = true;
    _indexTimer?.cancel();
    _indexDirty = false;
    _dirtySince = null;
    try {
      await _publishIndexNow();
    } finally {
      _publishRunning = false;
      if (_indexDirty) _scheduleIndex();
    }
  }

  /// Many changes in a row (a big upload, a folder move) produce one index
  /// upload after things go quiet, not one per change.
  void _scheduleIndex({Duration delay = const Duration(seconds: 30)}) {
    _dirtySince ??= DateTime.now();
    state.metaDirty = true;
    // However busy things are, wait at most 3 minutes in total, so other
    // devices see your upload total soon and the daily limit holds.
    final left = const Duration(minutes: 3) - DateTime.now().difference(_dirtySince!);
    final wait = left < delay ? (left.isNegative ? Duration.zero : left) : delay;
    _indexDirty = true;
    _indexTimer?.cancel();
    _indexTimer = Timer(wait, () => unawaited(flushIndex()));
  }

  DateTime? _dirtySince;
  DateTime _lastPull = DateTime.fromMillisecondsSinceEpoch(0);

  /// Looks at what your other devices have uploaded today, at most every
  /// 90 seconds, so the daily limit counts all of them.
  Future<void> _refreshFromOtherDevices() async {
    if (DateTime.now().difference(_lastPull) < const Duration(seconds: 90)) {
      return;
    }
    _lastPull = DateTime.now();
    try {
      await _pullRemoteIndex();
    } catch (_) {
      // Offline: carry on with what is known.
    }
  }

  /// Publishes the index now if something changed since the last time.
  Future<void> flushIndex() async {
    _indexTimer?.cancel();
    if (!_indexDirty) return;
    try {
      await _publishIndex();
    } catch (e) {
      AppLog.write('Index update failed: $e', level: 'error');
      _scheduleIndex(delay: const Duration(minutes: 2));
    }
  }

  Future<void> _publishIndexNow() async {
    if (hasEncryption && crypto == null) return; // names must stay hidden
    try {
      await _pullRemoteIndex();
    } on NeedsUnlock {
      return;
    } on FormatException {
      // An unreadable index is replaced by this one.
      state.needFullIndex = true;
    } on TdError {
      // Offline reads should not stop us from publishing.
    }
    final mirrorMissing = mirrorReady && state.indexMirrorMsgId == null;
    final kind = choosePublish(
      needFull: state.needFullIndex,
      pinnedExists: _remotePinnedId != null,
      mirrorMissing: mirrorMissing,
      updatesInChannel: _remoteUpdateIds.length,
      snapshotBytes: state.snapshotBytes,
      updateBytes: state.deltaBytes,
      pendingFiles: state.pending.length,
      totalFiles: state.entries.length,
      newDeletions: state.deleted.length > state.publishedDeleted,
      metaDirty: state.metaDirty,
    );
    switch (kind) {
      case PublishKind.nothing:
        return;
      case PublishKind.update:
        await _publishUpdate();
      case PublishKind.full:
        await _publishFull();
    }
  }

  /// Sends only what changed since the last update, and adds it to the list
  /// in the pinned index's caption. A few kilobytes, however big the drive is.
  Future<void> _publishUpdate() async {
    final batch = {...state.pending};
    final deletedFrom = state.publishedDeleted;
    final deletedNow = state.deleted.length;
    final wasMetaDirty = state.metaDirty;
    state.pending.clear();
    state.metaDirty = false;
    final tmp = await getTemporaryDirectory();
    final file = File(p.join(tmp.path, 'gramdrive-update.gdx'));
    try {
      final bytes = await encodeIndexFile(state, crypto,
          onlyIds: batch, deletedFrom: deletedFrom);
      await file.writeAsBytes(bytes);
      final withMirror = mirrorReady && state.indexMirrorMsgId != null;
      final vaultId = await _withFloodWait(
        null,
        () => _sendDocument(vault, _vaultWaiter, state.vaultChatId!, file.path, 'gdupdate'),
      );
      int? mirrorId;
      final vaultList = [..._remoteUpdateIds, vaultId];
      var vaultCaptionSet = false;
      try {
        var mirrorList = <int>[];
        if (withMirror) {
          mirrorId = await _forward(
            vaultId,
            ChatPair(state.vaultChatId!, state.mirrorChatId!),
          );
          final head = await _pinnedMessage(mirror, state.mirrorChatId);
          mirrorList = head == null ? [] : parseIndexCaption(head.$2);
        }
        await _setCaption(vault, state.vaultChatId!, _remotePinnedId!, indexCaption(vaultList));
        vaultCaptionSet = true;
        if (withMirror) {
          await _setCaption(mirror, state.mirrorChatId!, state.indexMirrorMsgId!,
              indexCaption([...mirrorList, mirrorId!]));
        }
      } catch (_) {
        // Do not leave a stray file in the channels, and next time send a
        // full index, which does not depend on the caption.
        state.needFullIndex = true;
        try {
          if (vaultCaptionSet) {
            // Readers must not be pointed at a file that is about to go.
            await _setCaption(vault, state.vaultChatId!, _remotePinnedId!,
                indexCaption(_remoteUpdateIds));
          }
          await vault.client.send({
            '@type': 'deleteMessages',
            'chat_id': state.vaultChatId,
            'message_ids': [vaultId],
            'revoke': true,
          });
          if (mirrorId != null) {
            await mirror.client.send({
              '@type': 'deleteMessages',
              'chat_id': state.mirrorChatId,
              'message_ids': [mirrorId],
              'revoke': true,
            });
          }
        } catch (_) {}
        rethrow;
      }
      _remoteUpdateIds = vaultList;
      state.myDeltas.add(vaultId);
      state.appliedDeltas.add(vaultId);
      state.deltaBytes += bytes.length;
      state.publishedDeleted = deletedNow;
      await state.save();
    } catch (_) {
      // Nothing was lost: it is all still waiting to be sent.
      state.pending.addAll(batch);
      state.metaDirty = state.metaDirty || wasMetaDirty;
      rethrow;
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> _setCaption(AccountController who, int chat, int message, String text) =>
      who.client.send({
        '@type': 'editMessageCaption',
        'chat_id': chat,
        'message_id': message,
        'caption': {'@type': 'formattedText', 'text': text},
      });

  /// Sends the whole index, pins it, and removes the old one and its updates.
  Future<void> _publishFull() async {
    final batch = {...state.pending};
    final deletedNow = state.deleted.length;
    final wasMetaDirty = state.metaDirty;
    final wasNeedFull = state.needFullIndex;
    state.pending.clear();
    state.metaDirty = false;
    final tmp = await getTemporaryDirectory();
    final file = File(p.join(tmp.path, 'gramdrive-index.gdx'));
    try {
      final bytes = await encodeIndexFile(state, crypto);
      await file.writeAsBytes(bytes);
      final withMirror = mirrorReady;
      final mirrorBefore = withMirror ? await _pinnedMessage(mirror, state.mirrorChatId) : null;
      final vaultId = await _withFloodWait(
        null,
        () => _sendDocument(
          vault,
          _vaultWaiter,
          state.vaultChatId!,
          file.path,
          indexCaption(const []),
        ),
      );
      await vault.client.send({
        '@type': 'pinChatMessage',
        'chat_id': state.vaultChatId,
        'message_id': vaultId,
        'disable_notification': true,
        'only_for_self': false,
      });
      int? mirrorId;
      if (withMirror) {
        mirrorId = await _forward(
          vaultId,
          ChatPair(state.vaultChatId!, state.mirrorChatId!),
        );
        await mirror.client.send({
          '@type': 'pinChatMessage',
          'chat_id': state.mirrorChatId,
          'message_id': mirrorId,
          'disable_notification': true,
          'only_for_self': false,
        });
      }
      // Remove what this index replaces, so the channels stay tidy: the old
      // index and the updates that followed it.
      final oldVault = {state.indexVaultMsgId, _remotePinnedId, ..._remoteUpdateIds}
        ..remove(null)
        ..remove(vaultId);
      final oldMirror = {
        state.indexMirrorMsgId,
        mirrorBefore?.$1,
        ...(mirrorBefore == null ? const <int>[] : parseIndexCaption(mirrorBefore.$2)),
      }
        ..remove(null)
        ..remove(mirrorId);
      state.indexVaultMsgId = vaultId;
      if (withMirror) state.indexMirrorMsgId = mirrorId;
      _remotePinnedId = vaultId;
      _remoteUpdateIds = [];
      state.deltaVault = [];
      state.deltaMirror = [];
      state.myDeltas.clear();
      state.appliedDeltas.clear();
      state.deltaBytes = 0;
      state.snapshotBytes = bytes.length;
      state.publishedDeleted = deletedNow;
      state.needFullIndex = false;
      await state.save();
      if (oldVault.isNotEmpty) {
        await vault.client.send({
          '@type': 'deleteMessages',
          'chat_id': state.vaultChatId,
          'message_ids': oldVault.cast<int>().toList(),
          'revoke': true,
        });
      }
      if (withMirror && oldMirror.isNotEmpty) {
        await mirror.client.send({
          '@type': 'deleteMessages',
          'chat_id': state.mirrorChatId,
          'message_ids': oldMirror.cast<int>().toList(),
          'revoke': true,
        });
      }
    } catch (_) {
      state.pending.addAll(batch);
      state.metaDirty = state.metaDirty || wasMetaDirty;
      state.needFullIndex = wasNeedFull || state.needFullIndex;
      rethrow;
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  // ---- Replacing an account -----------------------------------------------

  /// Puts each account in the role the saved state says it plays.
  void _applyRoles() {
    final swapped = vault.id != 'vault';
    if (state.rolesSwapped != swapped) {
      final t = vault;
      vault = mirror;
      mirror = t;
    }
    vault.setLabel('Vault account');
    mirror.setLabel('Mirror account (optional, recommended)');
    vault.note = null;
    mirror.note = 'Optional but recommended: a second account keeps a second '
        'copy of everything. You can add it any time.';
  }

  /// The mirror account is lost (banned, deleted, locked out). Wipes that
  /// slot so a new account can sign in, then call [rebuildMirror].
  Future<void> startReplaceMirror() async {
    state.recoveryStep = 'newMirror';
    state.needFullIndex = true;
    state.mirrorJoined = false;
    await state.save();
    _say('Sign in the new mirror account, then press Rebuild mirror');
    await mirror.wipeAndRestart();
    notifyListeners();
  }

  /// The vault account is lost. The mirror account takes over as the vault,
  /// and the lost account's slot is wiped for a new mirror account.
  Future<PromoteResult> startPromoteMirror() async {
    if ((state.mirrorChatId ?? 0) == 0) {
      throw TdError(0, 'There is no mirror to promote');
    }
    final result = promoteMirrorState(state);
    state.needFullIndex = true;
    state.recoveryStep = 'newMirror';
    await state.save();
    final oldVault = vault;
    vault = mirror;
    mirror = oldVault;
    vault.setLabel('Vault account');
    mirror.setLabel('Mirror account (optional, recommended)');
    // The old mirror channels now belong to the vault role: rename them.
    for (final key in ['main', ...state.channels.keys]) {
      final pair = chatsOf(key);
      if (pair == null || pair.vault == 0) continue;
      try {
        await vault.client.send({
          '@type': 'setChatTitle',
          'chat_id': pair.vault,
          'title': key == 'main'
              ? 'GramDrive Vault'
              : (_channelTitles[key] ?? 'GramDrive $key'),
        });
      } on TdError {
        // The title is cosmetic; recovery goes on.
      }
    }
    _say('Sign in the new mirror account, then press Rebuild mirror');
    await mirror.wipeAndRestart();
    notifyListeners();
    return result;
  }

  /// Both accounts work: make the mirror the primary and the primary the
  /// mirror. No data moves; the roles and channels trade places.
  Future<void> swapRoles() async {
    if (!mirrorReady) throw TdError(0, 'There is no mirror account yet');
    if (vault.step != AuthStep.ready || mirror.step != AuthStep.ready) {
      throw TdError(0, 'Both accounts must be signed in');
    }
    final missing = state.entries.where((e) =>
        e.vaultMsgIds.isNotEmpty &&
        (e.mirrorMsgIds.length != e.vaultMsgIds.length ||
            e.mirrorMsgIds.contains(0)));
    if (missing.isNotEmpty) {
      throw TdError(0,
          '${missing.length} files are not in the mirror yet. Use "Sync mirror" first.');
    }
    swapRolesState(state);
    state.needFullIndex = true;
    final old = vault;
    vault = mirror;
    mirror = old;
    vault.setLabel('Vault account');
    mirror.setLabel('Mirror account (optional, recommended)');
    await state.save();
    // The new primary owns the old mirror channels: give them the vault
    // names, and let the new mirror read them.
    for (final key in ['main', ...state.channels.keys]) {
      final pair = chatsOf(key);
      if (pair == null || pair.vault == 0 || pair.mirror == 0) continue;
      final title = key == 'main'
          ? 'GramDrive Vault'
          : (_channelTitles[key] ?? 'GramDrive $key');
      try {
        await vault.client.send({'@type': 'setChatTitle', 'chat_id': pair.vault, 'title': title});
        await mirror.client.send({'@type': 'setChatTitle', 'chat_id': pair.mirror, 'title': '$title (mirror)'});
        final link = await vault.client.send({
          '@type': 'createChatInviteLink',
          'chat_id': pair.vault,
          'name': 'mirror',
          'expiration_date': 0,
          'member_limit': 1,
          'creates_join_request': false,
        });
        await mirror.client.send({
          '@type': 'joinChatByInviteLink',
          'invite_link': link['invite_link'],
        });
      } on TdError catch (e) {
        if (!e.message.contains('USER_ALREADY_PARTICIPANT')) rethrow;
      }
      await Future<void>.delayed(Duration(seconds: 3 + _random.nextInt(4)));
    }
    _say('The mirror is now the primary account');
    await _publishIndex();
    notifyListeners();
  }

  bool rebuilding = false;

  /// Gives the new mirror account its own copy of everything: new private
  /// channels, joined to the vault, then a server-side copy of every part.
  /// It can be stopped and started again; finished parts are not repeated.
  Future<String> rebuildMirror() async {
    if (rebuilding) return 'Already rebuilding';
    if (mirror.step != AuthStep.ready) {
      return 'Sign in the new mirror account first';
    }
    if (hasEncryption && crypto == null) return 'Unlock encryption first';
    rebuilding = true;
    state.needFullIndex = true;
    state.recoveryStep = 'rebuilding';
    await state.save();
    notifyListeners();
    _beginActivity('Rebuilding mirror');
    try {
      // 1. A mirror channel for each vault channel.
      for (final key in ['main', ...state.channels.keys]) {
        final pair = chatsOf(key);
        if (pair == null || pair.vault == 0 || pair.mirror != 0) continue;
        _say('Creating the mirror channel for $key…');
        final title = key == 'main'
            ? 'GramDrive Mirror'
            : '${_channelTitles[key] ?? 'GramDrive $key'} (mirror)';
        final mirrorChat = await _createChannel(mirror, title);
        final link = await vault.client.send({
          '@type': 'createChatInviteLink',
          'chat_id': pair.vault,
          'name': 'mirror',
          'expiration_date': 0,
          'member_limit': 1,
          'creates_join_request': false,
        });
        await mirror.client.send({
          '@type': 'joinChatByInviteLink',
          'invite_link': link['invite_link'],
        });
        if (key == 'main') {
          state.mirrorChatId = mirrorChat;
          state.mirrorJoined = true;
        } else {
          state.channels[key] = [pair.vault, mirrorChat];
        }
        await state.save();
        await Future<void>.delayed(Duration(seconds: 6 + _random.nextInt(8)));
      }

      // 2. Copy every part. Progress is saved after each one.
      final todo = state.entries
          .where((e) =>
              e.vaultMsgIds.isNotEmpty &&
              e.mirrorMsgIds.length < e.vaultMsgIds.length)
          .toList();
      for (var i = 0; i < todo.length; i++) {
        _say('Copying to the new mirror: file ${i + 1} of ${todo.length}');
        await _mirrorEntry(null, todo[i]);
      }

      // 3. Thumbnail packs.
      final main = chatsOf('main')!;
      for (final pack in state.packs.values) {
        if ((pack['m'] ?? 0) == 0 && (pack['v'] ?? 0) != 0) {
          pack['m'] = await _forward(pack['v']!, main);
          await state.save();
        }
      }

      state.recoveryStep = '';
      await state.save();
      _say('The new mirror is complete');
      await _publishIndex();
      return 'The new mirror is complete';
    } on TdError catch (e) {
      _say('Rebuild stopped: ${e.message}. Press Rebuild mirror to continue.');
      return 'Stopped: ${e.message}';
    } finally {
      rebuilding = false;
      _endActivity();
      notifyListeners();
    }
  }

  /// How much local disk space previews, thumbnails and downloaded Telegram
  /// files use on this device right now. None of it is unique: everything
  /// can be fetched from Telegram again once it is cleared.
  Future<int> cacheBytes() async {
    var total = 0;
    for (final dir in [_previewDir, _thumbDir]) {
      if (!await dir.exists()) continue;
      await for (final f in dir.list(recursive: true)) {
        if (f is File) {
          try {
            total += await f.length();
          } catch (_) {}
        }
      }
    }
    for (final who in {vault, mirror}) {
      if (who.step != AuthStep.ready) continue;
      try {
        final r = await who.client.send({'@type': 'getStorageStatisticsFast'});
        total += (r['files_size'] as int?) ?? 0;
      } catch (_) {}
    }
    return total;
  }

  bool clearingCache = false;

  /// Deletes previews and thumbnails (both rebuilt on demand) and every
  /// downloaded Telegram file that was not explicitly kept with "Keep on
  /// this device" (those live in their own, separate folder, untouched
  /// here). Nothing is removed from Telegram.
  Future<void> clearCache() async {
    clearingCache = true;
    notifyListeners();
    try {
      // A thumbnail is only safe to delete once it is also packed into
      // Telegram; otherwise it has no backup and clearing it would leave
      // that photo blank in the grid until it is opened and redownloaded.
      try {
        await flushThumbPacks(all: true);
      } catch (_) {}
      for (final dir in [_thumbDir, _previewDir]) {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
          await dir.create(recursive: true);
        }
      }
      _thumbLru.clear();
      _previewLru.clear();
      _thumbMissing.clear();
      for (final who in {vault, mirror}) {
        if (who.step != AuthStep.ready) continue;
        try {
          await who.client.send({
            '@type': 'optimizeStorage',
            'size': 0,
            'ttl': 0,
            'count': 0,
            'immunity_delay': 0,
            'file_types': <Map<String, dynamic>>[],
            'chat_ids': <int>[],
            'exclude_chat_ids': <int>[],
            'return_deleted_file_statistics': false,
            'chat_limit': 0,
          });
        } catch (_) {}
      }
    } finally {
      clearingCache = false;
      notifyListeners();
    }
  }

  /// Forgets this drive on this device only (nothing is deleted from
  /// Telegram). Use it on a second device after an account was replaced,
  /// then recover the drive again.
  Future<void> forgetDriveOnThisDevice() async {
    state.clear();
    _applyRoles();
    queue.clear();
    _thumbLru.clear();
    _previewLru.clear();
    _thumbMissing.clear();
    await state.save();
    await _saveQueue();
    for (final dir in [_thumbDir, _previewDir]) {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
        await dir.create(recursive: true);
      }
    }
    _say('Not set up yet');
    notifyListeners();
  }

  /// Deletes every GramDrive channel from Telegram (vault, mirror, and every
  /// per-type channel), then forgets the drive on this device. There is no
  /// undo: every file, folder and album in Telegram is gone, and a fresh
  /// vault is created next time the drive is set up. Call only after the
  /// user has confirmed this in the UI. Returns a summary to show them,
  /// since a channel this account can no longer reach stays behind in
  /// Telegram and needs deleting by hand.
  Future<String> resetEverything() async {
    if (running || rebuilding) {
      throw TdError(409, 'An upload or mirror rebuild is in progress');
    }
    final chats = (state.indexJson()['chats'] as Map).values.cast<List>();
    var deleted = 0, failed = 0;
    for (final pair in chats) {
      final vaultId = pair.isNotEmpty ? pair[0] as int : 0;
      final mirrorId = pair.length > 1 ? pair[1] as int : 0;
      if (vaultId != 0) {
        if (await _deleteChat(vault, vaultId)) {
          deleted++;
        } else {
          failed++;
        }
      }
      if (mirrorId != 0) {
        if (await _deleteChat(mirror, mirrorId)) {
          deleted++;
        } else {
          failed++;
        }
      }
    }
    await forgetDriveOnThisDevice();
    final channel = deleted == 1 ? 'channel' : 'channels';
    return failed == 0
        ? 'Deleted $deleted $channel from Telegram. GramDrive is empty; set it '
            'up again whenever you like.'
        : 'Deleted $deleted $channel from Telegram, but $failed could not be '
            'reached and are still there. Open Telegram and delete them by '
            'hand. GramDrive itself is empty; set it up again whenever you '
            'like.';
  }

  /// Makes sure [who]'s session knows [chatId] before trying to delete it: a
  /// chat TDLib has never loaded (common right after a fresh sign-in) fails
  /// silently otherwise, leaving it behind in Telegram with the reset
  /// reporting success anyway.
  Future<bool> _deleteChat(AccountController who, int chatId) async {
    if (!await _chatKnown(who, chatId)) return false;
    try {
      await who.client.send({'@type': 'deleteChat', 'chat_id': chatId});
      return true;
    } on TdError {
      return false;
    }
  }
}
