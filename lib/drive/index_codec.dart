import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../crypto/crypto_vault.dart';
import 'drive_state.dart';
import 'versions.dart';

/// The index is encrypted but this device does not have the key yet.
/// [keyBundle] holds the wrapped keys found in the index, so the passphrase
/// or recovery key can be checked against them.
class NeedsUnlock implements Exception {
  NeedsUnlock(this.keyBundle);
  final Map<String, dynamic> keyBundle;
  @override
  String toString() => 'Enter your passphrase or recovery key to continue';
}

class DecodedIndex {
  DecodedIndex(this.header, this.index);
  final Map<String, dynamic> header;
  final Map<String, dynamic> index;

  /// A small update that follows the full index, not a whole index.
  bool get isDelta => header['delta'] == true;
}

Uint8List _u32(int n) => (ByteData(4)..setUint32(0, n)).buffer.asUint8List();

/// GDIX file: 'GDIX', header length, a small JSON header (with the wrapped
/// keys when encrypted), then the gzip-compressed index, sealed if encrypted.
///
/// With [onlyIds] it is a small update: just those files (and the deletions
/// from [deletedFrom] on) plus the small shared parts.
Future<Uint8List> encodeIndexFile(
  DriveState state,
  CryptoVault? crypto, {
  Set<String>? onlyIds,
  int deletedFrom = 0,
}) async {
  final body = gzip.encode(utf8.encode(jsonEncode(
      state.indexJson(onlyIds: onlyIds, deletedFrom: deletedFrom))));
  final sealed = crypto != null;
  final header = utf8.encode(jsonEncode({
    'gdindex': 2,
    if (onlyIds != null) 'delta': true,
    'encrypted': sealed,
    if (sealed) 'keys': state.keyBundle,
  }));
  final payload = sealed ? await crypto.encryptBlob(body) : body;
  return Uint8List.fromList(
      [...utf8.encode('GDIX'), ..._u32(header.length), ...header, ...payload]);
}

Future<DecodedIndex> decodeIndexFile(Uint8List bytes, CryptoVault? crypto) async {
  if (bytes.length < 8 || utf8.decode(bytes.sublist(0, 4)) != 'GDIX') {
    throw const FormatException('Not a GramDrive index');
  }
  final headerLength = ByteData.sublistView(bytes).getUint32(4);
  final header = jsonDecode(utf8.decode(bytes.sublist(8, 8 + headerLength)))
      as Map<String, dynamic>;
  final payload = Uint8List.sublistView(bytes, 8 + headerLength);
  final List<int> body;
  if (header['encrypted'] == true) {
    if (crypto == null) {
      throw NeedsUnlock((header['keys'] as Map).cast<String, dynamic>());
    }
    body = await crypto.decryptBlob(payload);
  } else {
    body = payload;
  }
  final index =
      jsonDecode(utf8.decode(gzip.decode(body))) as Map<String, dynamic>;
  return DecodedIndex(header, index);
}

class MergeResult {
  MergeResult({this.changedLocal = false, this.remoteMissing = false});

  /// This device learned something new from the remote index.
  bool changedLocal;

  /// The remote index lacks something this device has: publish again.
  bool remoteMissing;
}

/// Combines a remote index into [s]. Files are matched by id: nothing is
/// ever dropped unless it was deleted on purpose, and for name and folder the
/// newer change wins.
///
/// With [partial] the remote holds only some of the files and deletions (an
/// update, or the index before its updates), so a file missing there is not
/// a reason to publish again.
MergeResult mergeIndex(DriveState s, Map<String, dynamic> r, {bool partial = false}) {
  final res = MergeResult();

  // Channels.
  final chats = (r['chats'] as Map? ?? {}).cast<String, dynamic>();
  chats.forEach((key, value) {
    final ids = (value as List).cast<int>();
    if (key == 'main') {
      if (s.vaultChatId == null) {
        s.vaultChatId = ids[0];
        s.mirrorChatId = ids[1];
        s.mirrorJoined = ids[1] != 0;
        res.changedLocal = true;
      }
    } else if (!s.channels.containsKey(key)) {
      s.channels[key] = ids.toList();
      res.changedLocal = true;
    }
  });
  if (s.vaultChatId != null && !chats.containsKey('main')) {
    res.remoteMissing = true;
  }
  if (s.channels.keys.any((k) => !chats.containsKey(k))) {
    res.remoteMissing = true;
  }

  // Deleted files.
  final remoteDeleted = (r['deleted'] as Map? ?? {})
      .map((k, v) => MapEntry('$k', '$v'));
  remoteDeleted.forEach((id, when) {
    if (!s.deleted.containsKey(id)) {
      s.deleted[id] = when;
      res.changedLocal = true;
    }
  });
  if (!partial && s.deleted.keys.any((id) => !remoteDeleted.containsKey(id))) {
    res.remoteMissing = true;
  }
  final before = s.entries.length;
  s.entries.removeWhere((e) => s.deleted.containsKey(e.id));
  if (s.entries.length != before) res.changedLocal = true;

  // Folders.
  final remoteFolders = ((r['folders'] as List?) ?? []).cast<String>().toSet();
  for (final f in remoteFolders) {
    if (s.folders.add(f)) res.changedLocal = true;
  }
  if (s.folders.any((f) => !remoteFolders.contains(f))) res.remoteMissing = true;

  // Albums.
  final remoteAlbums = ((r['albums'] as List?) ?? []).cast<String>().toSet();
  for (final a in remoteAlbums) {
    if (s.albums.add(a)) res.changedLocal = true;
  }
  if (s.albums.any((a) => !remoteAlbums.contains(a))) res.remoteMissing = true;

  // Thumbnail packs.
  final remotePacks = (r['packs'] as Map? ?? {}).cast<String, dynamic>();
  remotePacks.forEach((id, v) {
    if (!s.packs.containsKey(id)) {
      s.packs[id] = (v as Map).map((a, b) => MapEntry('$a', b as int));
      res.changedLocal = true;
    }
  });
  if (s.packs.keys.any((id) => !remotePacks.containsKey(id))) {
    res.remoteMissing = true;
  }

  // Files.
  final remoteEntries = [
    for (final j in (r['entries'] as List? ?? []))
      DriveEntry.fromJson((j as Map).cast<String, dynamic>()),
  ].where((e) => !s.deleted.containsKey(e.id)).toList();
  final local = {for (final e in s.entries) e.id: e};
  final remoteIds = <String>{};
  for (final re in remoteEntries) {
    remoteIds.add(re.id);
    final le = local[re.id];
    if (le == null) {
      s.entries.add(re);
      res.changedLocal = true;
    } else {
      _mergeEntry(le, re, res);
    }
  }
  if (!partial && s.entries.any((e) => e.complete && !remoteIds.contains(e.id))) {
    res.remoteMissing = true;
  }

  // Upload pacing, so a second device does not start from zero.
  final first = r['firstUploadDay'] as String?;
  if (first != null &&
      (s.firstUploadDay == null || first.compareTo(s.firstUploadDay!) < 0)) {
    s.firstUploadDay = first;
    res.changedLocal = true;
  }
  // Every device's row is merged on its own, so counts add up across
  // devices and nobody's total is overwritten.
  (r['ledger'] as Map? ?? {}).forEach((device, days) {
    final mine = s.ledger.putIfAbsent('$device', () => {});
    (days as Map).forEach((day, value) {
      final bytes = value as int;
      if (bytes > (mine['$day'] ?? 0)) {
        mine['$day'] = bytes;
        res.changedLocal = true;
      }
    });
  });
  for (final entry in s.ledger.entries) {
    final theirs = (r['ledger'] as Map? ?? {})[entry.key] as Map?;
    for (final day in entry.value.entries) {
      if ((theirs?[day.key] as int? ?? 0) < day.value) res.remoteMissing = true;
    }
  }
  // Two devices may each have uploaded a new version at the same time.
  if (settleVersions(s)) res.changedLocal = true;
  return res;
}

void _mergeEntry(DriveEntry a, DriveEntry b, MergeResult res) {
  final differs = a.name != b.name ||
      a.folder != b.folder ||
      a.favorite != b.favorite ||
      a.archived != b.archived ||
      a.albums.join('\u0000') != b.albums.join('\u0000') ||
      a.trashedAt != b.trashedAt ||
      a.supersededAt != b.supersededAt;
  if (b.modifiedAt.compareTo(a.modifiedAt) > 0) {
    if (differs) {
      a.name = b.name;
      a.folder = b.folder;
      a.favorite = b.favorite;
      a.archived = b.archived;
      a.albums = b.albums.toList();
      a.trashedAt = b.trashedAt;
      a.supersededAt = b.supersededAt;
      a.lineage = b.lineage;
    }
    a.modifiedAt = b.modifiedAt;
    res.changedLocal = true;
  } else if (a.modifiedAt.compareTo(b.modifiedAt) > 0 && differs) {
    res.remoteMissing = true;
  }

  void longer(List<int> mine, List<int> theirs) {
    if (theirs.length > mine.length) {
      mine
        ..clear()
        ..addAll(theirs);
      res.changedLocal = true;
    } else if (mine.length > theirs.length) {
      res.remoteMissing = true;
    }
  }

  longer(a.vaultMsgIds, b.vaultMsgIds);
  longer(a.mirrorMsgIds, b.mirrorMsgIds);

  if (b.complete && !a.complete) {
    a.complete = true;
    res.changedLocal = true;
  } else if (a.complete && !b.complete) {
    res.remoteMissing = true;
  }
  if (a.takenAt == null && b.takenAt != null) {
    a.takenAt = b.takenAt;
    res.changedLocal = true;
  }
  if (a.aspect == null && b.aspect != null) {
    a.aspect = b.aspect;
    res.changedLocal = true;
  }
  if (a.thumbRef == null && b.thumbRef != null) {
    a.thumbRef = b.thumbRef;
    res.changedLocal = true;
  } else if (a.thumbRef != null && b.thumbRef == null) {
    res.remoteMissing = true;
  }
}
