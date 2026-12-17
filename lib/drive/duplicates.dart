import 'drive_state.dart';

/// Files with exactly the same contents, whatever their names or folders.
class DupGroup {
  DupGroup(this.sha256, this.items) : keeper = items.first;

  final String sha256;
  final List<DriveEntry> items;

  /// The copy that stays. The others are the extras.
  DriveEntry keeper;

  List<DriveEntry> get extras => [for (final e in items) if (e.id != keeper.id) e];
  int get extraBytes => extras.fold(0, (a, e) => a + e.size);
}

/// How much a copy is worth keeping. A star, albums and the second account's
/// copy all count, and so does being encrypted. Ties go to the oldest.
int keeperScore(DriveEntry e) =>
    (e.favorite ? 40 : 0) +
    e.albums.length * 10 +
    (e.encrypted ? 4 : 0) +
    (e.mirrorMsgIds.length >= e.parts ? 2 : 0) +
    (e.takenAt != null ? 1 : 0);

/// Groups the files that are exact copies of each other. Only stored files
/// that are visible count: not the Trash, not earlier versions, not empty
/// files, not half-uploaded ones.
List<DupGroup> findDuplicates(Iterable<DriveEntry> entries) {
  final bySha = <String, List<DriveEntry>>{};
  for (final e in entries) {
    if (!e.complete || e.trashedAt != null || e.supersededAt != null) continue;
    if (e.size <= 0 || e.sha256.isEmpty) continue;
    (bySha['${e.sha256}:${e.size}'] ??= []).add(e);
  }
  final groups = <DupGroup>[];
  for (final MapEntry(key: key, value: list) in bySha.entries) {
    if (list.length < 2) continue;
    list.sort((a, b) {
      final s = keeperScore(b) - keeperScore(a);
      if (s != 0) return s;
      final t = a.uploadedAt.compareTo(b.uploadedAt);
      return t != 0 ? t : a.id.compareTo(b.id);
    });
    groups.add(DupGroup(key.split(':').first, list));
  }
  // The biggest savings first.
  groups.sort((a, b) => b.extraBytes.compareTo(a.extraBytes));
  return groups;
}

/// What the kept copy should end up with, so nothing the owner set on any of
/// the copies is lost: a star on any copy, and every album.
({bool favorite, List<String> albums}) mergedMeta(DupGroup g) {
  final albums = <String>{for (final e in g.items) ...e.albums}.toList()..sort();
  return (favorite: g.items.any((e) => e.favorite), albums: albums);
}
