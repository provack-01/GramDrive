import 'dart:convert';

/// The index in Telegram is one full file, pinned, followed by small updates
/// (each a file with only what changed). The pinned message's caption lists
/// the updates, so a device knows which to read without searching the channel.
const maxUpdates = 40;

/// Caption of the pinned index: marks it, and lists the updates after it.
String indexCaption(List<int> updateIds) =>
    'gdindex3 ${jsonEncode({'d': updateIds})}';

bool isIndexCaption(String caption) => caption.startsWith('gdindex');

/// The updates listed in a pinned index's caption. An older caption (or an
/// unreadable one) lists none.
List<int> parseIndexCaption(String caption) {
  if (!caption.startsWith('gdindex3')) return const [];
  try {
    final j = jsonDecode(caption.substring(8).trim());
    return [for (final v in (j as Map)['d'] as List) (v as num).toInt()];
  } catch (_) {
    return const [];
  }
}

enum PublishKind { nothing, update, full }

/// What to send to Telegram now.
///
/// A full index when the person or the situation demands it (first time, new
/// accounts, something out of step), or when the updates have piled up. In
/// every other case only what changed.
PublishKind choosePublish({
  required bool needFull,
  required bool pinnedExists,
  required bool mirrorMissing,
  required int updatesInChannel,
  required int snapshotBytes,
  required int updateBytes,
  required int pendingFiles,
  required int totalFiles,
  required bool newDeletions,
  required bool metaDirty,
}) {
  if (needFull || !pinnedExists || mirrorMissing) return PublishKind.full;
  final nothingNew = pendingFiles == 0 && !newDeletions && !metaDirty;
  if (nothingNew) return PublishKind.nothing;
  if (updatesInChannel >= maxUpdates) return PublishKind.full;
  // Reading many updates costs more than reading one fresh index.
  final limit = snapshotBytes > 6 * 1024 * 1024 ? snapshotBytes ~/ 3 : 2 * 1024 * 1024;
  if (updateBytes > limit) return PublishKind.full;
  // So many changed files that an update would be as big as the index.
  if (pendingFiles > 500 && pendingFiles * 3 > totalFiles) return PublishKind.full;
  return PublishKind.update;
}
