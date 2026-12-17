import 'dart:math';

import 'drive_state.dart';

/// How one file turned out when it was downloaded again from one copy.
enum RestoreResult {
  /// Downloaded, rebuilt, and matches its checksum.
  ok,

  /// Only one part was checked (the file is too big to download in a test).
  okPartial,

  /// The downloaded data does not match what was stored.
  mismatch,

  /// The message or the file is gone from that copy.
  missing,

  /// Could not be tried (for example encryption is locked).
  skipped,

  /// Something else went wrong, such as a network error.
  error,
}

class RestoreCheck {
  RestoreCheck({
    required this.entry,
    required this.source,
    this.result,
    this.detail = '',
    this.bytes = 0,
  });

  final DriveEntry entry;

  /// 'vault' or 'mirror'.
  final String source;
  RestoreResult? result;
  String detail;
  int bytes;

  bool get done => result != null;
  bool get passed =>
      result == RestoreResult.ok || result == RestoreResult.okPartial;
  bool get failed =>
      result == RestoreResult.mismatch ||
      result == RestoreResult.missing ||
      result == RestoreResult.error;
}

class RestoreSummary {
  RestoreSummary(this.passed, this.failed, this.skipped);
  final int passed;
  final int failed;
  final int skipped;

  bool get clean => failed == 0 && passed > 0;

  String get headline {
    if (failed > 0) {
      return '$failed ${failed == 1 ? 'copy' : 'copies'} could not be restored';
    }
    if (passed == 0) return 'Nothing could be tested';
    return 'Every tested copy restored correctly';
  }
}

RestoreSummary summarizeRestore(Iterable<RestoreCheck> checks) {
  var passed = 0, failed = 0, skipped = 0;
  for (final c in checks) {
    if (c.passed) {
      passed++;
    } else if (c.failed) {
      failed++;
    } else if (c.result == RestoreResult.skipped) {
      skipped++;
    }
  }
  return RestoreSummary(passed, failed, skipped);
}

/// Picks files for a restore test: the oldest, the newest, an encrypted one,
/// a big one that is split into parts, then random ones. Testing an old file
/// matters because that is what you will need after a long time.
List<DriveEntry> pickSample(
  List<DriveEntry> candidates,
  int count, {
  required Random random,
  bool includeEncrypted = true,
}) {
  final pool = [
    for (final e in candidates)
      if (e.complete && e.supersededAt == null && (includeEncrypted || !e.encrypted)) e,
  ];
  if (pool.isEmpty || count <= 0) return [];
  final picked = <DriveEntry>[];
  void add(DriveEntry? e) {
    if (e != null && !picked.contains(e) && picked.length < count) picked.add(e);
  }

  final byAge = [...pool]..sort((a, b) => a.uploadedAt.compareTo(b.uploadedAt));
  add(byAge.first); // the oldest
  add(byAge.last); // the newest
  final encrypted = pool.where((e) => e.encrypted).toList();
  if (encrypted.isNotEmpty) add(encrypted[random.nextInt(encrypted.length)]);
  final split = pool.where((e) => e.parts > 1).toList();
  if (split.isNotEmpty) add(split[random.nextInt(split.length)]);

  final rest = pool.where((e) => !picked.contains(e)).toList()..shuffle(random);
  for (final e in rest) {
    if (picked.length >= count) break;
    add(e);
  }
  return picked;
}

/// Files up to this size are downloaded whole and checked against their
/// checksum. Bigger ones have a single part checked.
const fullCheckLimit = 300 * 1024 * 1024;

/// A test never downloads more than this in total.
const restoreTestBudget = 1536 * 1024 * 1024;
