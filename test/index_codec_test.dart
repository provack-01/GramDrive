import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/crypto/crypto_vault.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/index_codec.dart';

DriveEntry entry(String id, {String name = 'a.png', String folder = '', String at = '2026-01-01T00:00:00Z'}) =>
    DriveEntry(
      id: id, name: name, folder: folder, size: 10, sha256: 'x', parts: 1,
      uploadedAt: '2026-01-01T00:00:00Z', vaultMsgIds: [1], mirrorMsgIds: [2],
      complete: true, modifiedAt: at,
    );

DriveState stateWith(List<DriveEntry> entries) {
  final s = DriveState()
    ..vaultChatId = 11
    ..mirrorChatId = 22
    ..mirrorJoined = true;
  s.entries.addAll(entries);
  return s;
}

void main() {
  test('plain index round trip', () async {
    final s = stateWith([entry('1')])..folders.add('Trips');
    final bytes = await encodeIndexFile(s, null);
    final d = await decodeIndexFile(bytes, null);
    expect(d.index['entries'], hasLength(1));
    expect(d.index['folders'], ['Trips']);
    expect((d.index['chats'] as Map)['main'], [11, 22]);
  });

  test('encrypted index hides names and needs the key', () async {
    final (vault, recovery) = await CryptoVault.create('correct horse battery');
    final s = stateWith([entry('1', name: 'secret-holiday.png')])
      ..keyBundle = vault.bundle;
    final bytes = await encodeIndexFile(s, vault);
    expect(String.fromCharCodes(bytes).contains('secret-holiday'), isFalse);

    // A new device has no key: it learns the wrapped keys, then unlocks.
    Map<String, dynamic>? found;
    try {
      await decodeIndexFile(bytes, null);
      fail('should need unlocking');
    } on NeedsUnlock catch (e) {
      found = e.keyBundle;
    }
    final unlocked = await CryptoVault.unlockWithRecoveryKey(found, recovery);
    final d = await decodeIndexFile(bytes, unlocked);
    expect((d.index['entries'] as List).first['name'], 'secret-holiday.png');
  });

  test('rebuilding an empty device from a remote index', () {
    final remote = stateWith([entry('1'), entry('2', folder: 'A')])
      ..folders.add('A')
      ..channels['photos'] = [5, 6]
      ..firstUploadDay = '2026-01-01'
      ..ledger['other'] = {'2026-01-02': 500};
    final fresh = DriveState();
    final r = mergeIndex(fresh, remote.indexJson());
    expect(r.changedLocal, isTrue);
    expect(fresh.entries.map((e) => e.id), containsAll(['1', '2']));
    expect(fresh.vaultChatId, 11);
    expect(fresh.mirrorJoined, isTrue);
    expect(fresh.channels['photos'], [5, 6]);
    expect(fresh.bytesOn('2026-01-02'), 500);
    expect(fresh.firstUploadDay, '2026-01-01');
  });

  test('two devices: union of files, newer rename wins, deletes spread', () {
    final pc = stateWith([entry('1'), entry('2')]);
    final phone = stateWith([entry('1', name: 'renamed.png', at: '2026-02-01T00:00:00Z'), entry('3')]);
    final r = mergeIndex(pc, phone.indexJson());
    expect(pc.entries.map((e) => e.id).toSet(), {'1', '2', '3'});
    expect(pc.entries.firstWhere((e) => e.id == '1').name, 'renamed.png');
    expect(r.remoteMissing, isTrue); // the phone has not seen file 2

    final other = stateWith([entry('1'), entry('2')])..deleted['2'] = 'now';
    mergeIndex(pc, other.indexJson());
    expect(pc.entries.map((e) => e.id).toSet(), {'1', '3'});
  });

  test('merging an identical index changes nothing', () {
    final a = stateWith([entry('1')]);
    final b = stateWith([entry('1')]);
    final r = mergeIndex(a, b.indexJson());
    expect(r.changedLocal, isFalse);
    expect(r.remoteMissing, isFalse);
  });

  test('older local rename does not overwrite a newer remote one', () {
    final a = stateWith([entry('1', name: 'old.png', at: '2026-01-01T00:00:00Z')]);
    final b = stateWith([entry('1', name: 'new.png', at: '2026-03-01T00:00:00Z')]);
    mergeIndex(a, b.indexJson());
    expect(a.entries.first.name, 'new.png');
    final c = stateWith([entry('1', name: 'newest.png', at: '2026-04-01T00:00:00Z')]);
    final r = mergeIndex(c, b.indexJson());
    expect(c.entries.first.name, 'newest.png');
    expect(r.remoteMissing, isTrue);
    expect(Uint8List(0), isEmpty);
  });

  test('trashing on one device reaches the other, and putting back wins later', () {
    final pc = stateWith([entry('1')]);
    final phone = stateWith([entry('1')]);
    final e = phone.entries.first
      ..trashedAt = '2026-05-01T00:00:00Z'
      ..modifiedAt = '2026-05-01T00:00:00Z';
    expect(e.trashedAt, isNotNull);
    mergeIndex(pc, phone.indexJson());
    expect(pc.entries.first.trashedAt, '2026-05-01T00:00:00Z');

    // The PC puts it back later; the phone follows.
    pc.entries.first
      ..trashedAt = null
      ..modifiedAt = '2026-06-01T00:00:00Z';
    mergeIndex(phone, pc.indexJson());
    expect(phone.entries.first.trashedAt, isNull);
  });

  test('the daily allowance adds up across devices and never loses a count', () {
    final pc = stateWith([])..deviceId = 'pc';
    final phone = stateWith([])..deviceId = 'phone';
    pc.addBytes('2026-07-01', 3000);
    phone.addBytes('2026-07-01', 2000);

    mergeIndex(pc, phone.indexJson());
    mergeIndex(phone, pc.indexJson());
    expect(pc.bytesOn('2026-07-01'), 5000);
    expect(phone.bytesOn('2026-07-01'), 5000);

    // Both keep uploading while out of touch, then merge again.
    pc.addBytes('2026-07-01', 1000);
    phone.addBytes('2026-07-01', 500);
    mergeIndex(pc, phone.indexJson());
    mergeIndex(phone, pc.indexJson());
    expect(pc.bytesOn('2026-07-01'), 6500);
    expect(phone.bytesOn('2026-07-01'), 6500);
  });
}
