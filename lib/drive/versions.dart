import 'drive_state.dart';

/// How many earlier versions of a file are kept (besides the current one).
const defaultKeepVersions = 5;

String _clean(String path) =>
    path.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).join('/');

/// The file that [fresh] replaces: same folder and name, different content.
/// Files in the Trash, and earlier versions, are never replaced.
DriveEntry? findReplaced(DriveState s, DriveEntry fresh) {
  DriveEntry? best;
  for (final e in s.entries) {
    if (e.id == fresh.id || !e.complete) continue;
    if (e.supersededAt != null || e.trashedAt != null) continue;
    if (e.name != fresh.name || _clean(e.folder) != _clean(fresh.folder)) continue;
    if (e.sha256 == fresh.sha256) continue; // the same content is not a new version
    if (best == null || e.uploadedAt.compareTo(best.uploadedAt) > 0) best = e;
  }
  return best;
}

/// Makes [fresh] the current version of the file it replaces. The old one is
/// kept as an earlier version. Returns the file that was replaced, if any.
DriveEntry? linkVersion(DriveState s, DriveEntry fresh) {
  final old = findReplaced(s, fresh);
  if (old == null) return null;
  fresh.lineage = old.lineage;
  old.supersededAt = DateTime.now().toUtc().toIso8601String();
  old.touch();
  return old;
}

/// Every stored version of the file [e] belongs to, newest first. The first
/// is the current one.
List<DriveEntry> versionsOf(DriveState s, DriveEntry e) {
  final all = s.entries.where((x) => x.lineage == e.lineage && x.complete).toList()
    ..sort((a, b) => b.uploadedAt.compareTo(a.uploadedAt));
  // The current version always leads, whatever its upload date.
  final head = all.where((x) => x.supersededAt == null).toList();
  return [...head, ...all.where((x) => x.supersededAt != null)];
}

/// Earlier versions beyond [keep] (the oldest first to go). Only ids: the
/// caller deletes them.
List<String> versionsToPrune(DriveState s, String lineage, int keep) {
  final earlier = s.entries
      .where((x) => x.lineage == lineage && x.supersededAt != null)
      .toList()
    ..sort((a, b) => b.uploadedAt.compareTo(a.uploadedAt));
  return [for (final e in earlier.skip(keep)) e.id];
}

/// Brings an earlier version back as the current one. The version it
/// replaces becomes an earlier version, so nothing is lost. Returns false if
/// [versionId] is not an earlier version.
bool restoreVersion(DriveState s, String versionId) {
  final match = s.entries.where((e) => e.id == versionId);
  if (match.isEmpty) return false;
  final chosen = match.first;
  if (chosen.supersededAt == null) return false;
  final heads = s.entries
      .where((e) => e.lineage == chosen.lineage && e.supersededAt == null)
      .toList();
  final stamp = DateTime.now().toUtc().toIso8601String();
  for (final head in heads) {
    head.supersededAt = stamp;
    head.touch();
  }
  // It takes the place, name and trash state of the one it replaces.
  if (heads.isNotEmpty) {
    chosen.name = heads.first.name;
    chosen.folder = heads.first.folder;
    chosen.trashedAt = heads.first.trashedAt;
  }
  chosen.supersededAt = null;
  chosen.touch();
  return true;
}

/// After two devices' lists are merged, one file can end up with two current
/// versions (both uploaded a new one at the same time). The newest stays
/// current; the other is kept as an earlier version, so nothing is lost.
/// Returns true if anything changed.
bool settleVersions(DriveState s) {
  var changed = false;
  final byLineage = <String, List<DriveEntry>>{};
  for (final e in s.entries) {
    if (e.complete && e.supersededAt == null && e.lineage != e.id) {
      (byLineage[e.lineage] ??= []).add(e);
    }
  }
  // A lineage may also have one current version that is its own original.
  for (final e in s.entries) {
    if (e.complete && e.supersededAt == null && e.lineage == e.id) {
      if (byLineage.containsKey(e.lineage)) byLineage[e.lineage]!.add(e);
    }
  }
  final stamp = DateTime.now().toUtc().toIso8601String();
  byLineage.forEach((lineage, heads) {
    if (heads.length < 2) return;
    heads.sort((a, b) => b.uploadedAt.compareTo(a.uploadedAt));
    for (final loser in heads.skip(1)) {
      loser.supersededAt = stamp;
      loser.touch();
      changed = true;
    }
  });
  return changed;
}
