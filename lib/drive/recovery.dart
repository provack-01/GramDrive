import 'drive_state.dart';

/// What was lost when the mirror took over as the vault.
class PromoteResult {
  PromoteResult(this.lostFiles);

  /// Files with a part the mirror never had. They stay in the list as
  /// unfinished and can be uploaded again from the original.
  final List<String> lostFiles;
}

/// The vault account is gone and the mirror account takes its place.
///
/// The mirror's channels become the vault channels (that account owns them,
/// so they survive), and every message id the mirror held becomes the vault
/// id. The mirror side is emptied, to be rebuilt by a new account.
PromoteResult promoteMirrorState(DriveState s) {
  final lost = <String>[];

  s.vaultChatId = s.mirrorChatId;
  s.mirrorChatId = 0;
  s.mirrorJoined = false;
  s.channels.updateAll((key, ids) => [ids[1], 0]);

  for (final e in s.entries) {
    final survivors = e.mirrorMsgIds.where((id) => id > 0).toList();
    final intact =
        e.mirrorMsgIds.length >= e.vaultMsgIds.length && survivors.length == e.mirrorMsgIds.length;
    e.vaultMsgIds
      ..clear()
      ..addAll(e.mirrorMsgIds.takeWhile((id) => id > 0));
    e.mirrorMsgIds.clear();
    if (!intact && e.complete) {
      e.complete = false;
      lost.add(e.name);
    }
  }

  // Thumbnail packs follow the same rule.
  final dropped = <String>[];
  s.packs.removeWhere((id, pack) {
    final m = pack['m'] ?? 0;
    if (m == 0) {
      dropped.add(id);
      return true;
    }
    pack['v'] = m;
    pack['m'] = 0;
    return false;
  });
  for (final e in s.entries) {
    if (e.thumbRef != null && dropped.contains(e.thumbRef![0])) {
      e.thumbRef = null;
    }
  }

  s.indexVaultMsgId = s.indexMirrorMsgId;
  s.indexMirrorMsgId = null;
  s.rolesSwapped = !s.rolesSwapped;
  return PromoteResult(lost);
}

/// Both accounts are fine and the mirror becomes the primary (and the old
/// primary becomes the mirror). Both already hold every file, so nothing is
/// copied: the two sides simply trade names.
void swapRolesState(DriveState s) {
  final v = s.vaultChatId;
  s.vaultChatId = s.mirrorChatId;
  s.mirrorChatId = v;
  s.channels.updateAll((key, ids) => [ids[1], ids[0]]);
  for (final e in s.entries) {
    final vault = List<int>.of(e.vaultMsgIds);
    e.vaultMsgIds
      ..clear()
      ..addAll(e.mirrorMsgIds);
    e.mirrorMsgIds
      ..clear()
      ..addAll(vault);
  }
  for (final pack in s.packs.values) {
    final v = pack['v'] ?? 0;
    pack['v'] = pack['m'] ?? 0;
    pack['m'] = v;
  }
  final index = s.indexVaultMsgId;
  s.indexVaultMsgId = s.indexMirrorMsgId;
  s.indexMirrorMsgId = index;
  s.rolesSwapped = !s.rolesSwapped;
}
