import 'drive_state.dart';
import 'timeline.dart';

/// What GramDrive remembers about one photo or video it backed up from the
/// phone. The size and change time are those at the moment it was stored.
class BackedUpAsset {
  BackedUpAsset({
    required this.entryId,
    required this.size,
    required this.modifiedMs,
    required this.createdMs,
    required this.at,
  });

  final String entryId;
  final int size;
  final int modifiedMs;
  final int createdMs;
  final String at;

  Map<String, dynamic> toJson() => {
        'e': entryId,
        's': size,
        'm': modifiedMs,
        'c': createdMs,
        'a': at,
      };

  factory BackedUpAsset.fromJson(Map<String, dynamic> j) => BackedUpAsset(
        entryId: j['e'] as String,
        size: (j['s'] as num).toInt(),
        modifiedMs: (j['m'] as num).toInt(),
        createdMs: (j['c'] as num?)?.toInt() ?? 0,
        at: j['a'] as String? ?? '',
      );
}

/// Where a phone picture is filed in the drive.
String phoneFolder(String album, DateTime taken, {required bool byMonth}) {
  final clean = album.replaceAll(RegExp(r'[\\/]'), '_').trim();
  final base = 'Phone backup/${clean.isEmpty ? 'Camera' : clean}';
  return byMonth ? '$base/${yearMonthFolder(taken)}' : base;
}

enum FreeUpBlock {
  ok,
  notBackedUp,
  changedSince,
  missingInDrive,
  inTrash,
  notFullyStored,
  tooRecent,
  notChecked,
}

/// Whether one picture or video may be removed from the phone to make room.
/// Everything must agree: the drive holds a complete copy (and the mirror
/// too, if there is one), it is the same file that was stored, Telegram
/// itself confirmed the copies a moment ago, and it is not brand new.
FreeUpBlock canFreeUp({
  required BackedUpAsset? record,
  required DriveEntry? entry,
  required int localSize,
  required int localModifiedMs,
  required bool confirmedByTelegram,
  required bool needMirror,
  required Duration keepRecent,
  required DateTime now,
}) {
  if (record == null) return FreeUpBlock.notBackedUp;
  if (record.size != localSize || record.modifiedMs != localModifiedMs) {
    return FreeUpBlock.changedSince;
  }
  if (entry == null) return FreeUpBlock.missingInDrive;
  if (entry.trashedAt != null) return FreeUpBlock.inTrash;
  if (!entry.complete ||
      entry.size != localSize ||
      entry.vaultMsgIds.length < entry.parts ||
      (needMirror && entry.mirrorMsgIds.length < entry.parts) ||
      (needMirror && entry.mirrorMsgIds.take(entry.parts).any((id) => id <= 0))) {
    return FreeUpBlock.notFullyStored;
  }
  final created = DateTime.fromMillisecondsSinceEpoch(record.createdMs);
  if (now.difference(created) < keepRecent) return FreeUpBlock.tooRecent;
  if (!confirmedByTelegram) return FreeUpBlock.notChecked;
  return FreeUpBlock.ok;
}

String freeUpReason(FreeUpBlock b) => switch (b) {
      FreeUpBlock.ok => 'Safe to remove',
      FreeUpBlock.notBackedUp => 'Not backed up yet',
      FreeUpBlock.changedSince => 'Changed after it was backed up',
      FreeUpBlock.missingInDrive => 'Not found in the drive',
      FreeUpBlock.inTrash => 'Its copy is in the Trash',
      FreeUpBlock.notFullyStored => 'Not fully stored in every account',
      FreeUpBlock.tooRecent => 'Too recent, kept on the phone',
      FreeUpBlock.notChecked => 'Telegram did not confirm it',
    };
