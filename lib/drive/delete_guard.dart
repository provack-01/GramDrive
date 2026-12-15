/// How careful to be before removing files.
enum DeleteLevel {
  /// A few files: the usual one-line confirmation.
  normal,

  /// Many files: say exactly how many, and how much.
  serious,

  /// Half the library or a great many: the person must type a word.
  typed,
}

/// Decides how much care a removal needs.
///
/// [permanent] means the files are deleted from Telegram for good. Moving to
/// the Trash can be undone, so it needs less.
DeleteLevel assessDelete({
  required int count,
  required int total,
  required bool permanent,
}) {
  if (count <= 0 || total <= 0) return DeleteLevel.normal;
  final share = count / total;
  if (permanent) {
    if (count >= 20 || (count >= 5 && share >= 0.5)) return DeleteLevel.typed;
    if (count >= 5) return DeleteLevel.serious;
    return DeleteLevel.normal;
  }
  if (count >= 20 || (count >= 10 && share >= 0.5)) return DeleteLevel.serious;
  return DeleteLevel.normal;
}

/// The automatic clean-up of the Trash must never wipe out a big share of the
/// library by itself. If it would, it waits for the person to review it.
bool holdAutoPurge({required int count, required int total}) =>
    count >= 10 && total > 0 && count / total >= 0.5;

/// Thrown when a large permanent delete was asked for without the person
/// having confirmed it.
class MassDeleteBlocked implements Exception {
  MassDeleteBlocked(this.count, this.total);
  final int count;
  final int total;

  @override
  String toString() =>
      'This would permanently delete $count of $total files. Confirm it first.';
}

/// Files just moved to the Trash in one go, so it can be undone.
class BulkTrash {
  BulkTrash(this.ids) : at = DateTime.now();
  final List<String> ids;
  final DateTime at;
}
