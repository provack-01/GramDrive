import 'drive_state.dart';
import 'duplicates.dart';

class KindTotal {
  KindTotal(this.files, this.bytes);
  int files;
  int bytes;
}

class YearTotal {
  YearTotal(this.year, this.files, this.bytes);
  final int year;
  int files;
  int bytes;
}

/// What is in the drive, in numbers a person can act on.
class StorageOverview {
  int files = 0;
  int bytes = 0;
  final byKind = <String, KindTotal>{};
  final byYear = <YearTotal>[];
  final largest = <DriveEntry>[];

  /// Files that are not yet complete in the mirror (when there is one).
  int notInMirror = 0;
  int notInMirrorBytes = 0;
  int encryptedFiles = 0;
  int plainFiles = 0;

  int trashFiles = 0;
  int trashBytes = 0;

  /// Earlier versions kept next to the current ones.
  int versionFiles = 0;
  int versionBytes = 0;

  /// Extra copies of identical files.
  int duplicateFiles = 0;
  int duplicateBytes = 0;

  /// Files still being uploaded.
  int unfinished = 0;

  int get safeInBoth => files - notInMirror;
}

/// Counts everything once. [kindOf] turns a file name into 'photos',
/// 'videos', 'docs' or 'other'. [mirrorExpected] is true when a mirror
/// account is set up, so a file missing from it counts as unprotected.
StorageOverview buildOverview(
  Iterable<DriveEntry> all, {
  required String Function(String name) kindOf,
  required bool mirrorExpected,
  int top = 10,
}) {
  final o = StorageOverview();
  final live = <DriveEntry>[];
  final years = <int, YearTotal>{};
  for (final e in all) {
    if (!e.complete) {
      o.unfinished++;
      continue;
    }
    if (e.trashedAt != null) {
      o.trashFiles++;
      o.trashBytes += e.size;
      continue;
    }
    if (e.supersededAt != null) {
      o.versionFiles++;
      o.versionBytes += e.size;
      continue;
    }
    live.add(e);
    o.files++;
    o.bytes += e.size;
    final k = o.byKind.putIfAbsent(kindOf(e.name), () => KindTotal(0, 0));
    k.files++;
    k.bytes += e.size;
    final t = DateTime.tryParse(e.shownAt)?.toLocal();
    final y = years.putIfAbsent(t?.year ?? 0, () => YearTotal(t?.year ?? 0, 0, 0));
    y.files++;
    y.bytes += e.size;
    if (e.encrypted) {
      o.encryptedFiles++;
    } else {
      o.plainFiles++;
    }
    if (mirrorExpected &&
        (e.mirrorMsgIds.length < e.parts || e.mirrorMsgIds.take(e.parts).any((id) => id <= 0))) {
      o.notInMirror++;
      o.notInMirrorBytes += e.size;
    }
  }
  o.byYear
    ..addAll(years.values)
    ..sort((a, b) => b.year.compareTo(a.year));
  final sorted = [...live]..sort((a, b) => b.size.compareTo(a.size));
  o.largest.addAll(sorted.take(top));
  for (final g in findDuplicates(live)) {
    o.duplicateFiles += g.extras.length;
    o.duplicateBytes += g.extraBytes;
  }
  return o;
}
