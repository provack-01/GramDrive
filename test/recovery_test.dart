import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/index_codec.dart';
import 'package:gramdrive/drive/recovery.dart';

DriveEntry file(String id, List<int> vault, List<int> mirror, {String channel = 'main', int parts = 1}) =>
    DriveEntry(
      id: id, name: '$id.png', folder: '', size: 10, sha256: 'x', parts: parts,
      uploadedAt: '2026-01-01T00:00:00Z', vaultMsgIds: vault, mirrorMsgIds: mirror,
      complete: true, channel: channel,
    );

void main() {
  swapTests();
  test('the mirror becomes the vault and its ids replace the vault ids', () {
    final s = DriveState()
      ..vaultChatId = 100
      ..mirrorChatId = 200
      ..mirrorJoined = true
      ..indexVaultMsgId = 5
      ..indexMirrorMsgId = 7;
    s.channels['photos'] = [101, 201];
    s.entries.addAll([
      file('a', [1], [11]),
      file('b', [2, 3], [12, 13], channel: 'photos', parts: 2),
    ]);
    s.packs['p1'] = {'v': 20, 'm': 21, 'e': 1};

    final r = promoteMirrorState(s);

    expect(r.lostFiles, isEmpty);
    expect(s.vaultChatId, 200);
    expect(s.mirrorChatId, 0);
    expect(s.mirrorJoined, isFalse);
    expect(s.channels['photos'], [201, 0]);
    expect(s.entries[0].vaultMsgIds, [11]);
    expect(s.entries[1].vaultMsgIds, [12, 13]);
    expect(s.entries.every((e) => e.mirrorMsgIds.isEmpty), isTrue);
    expect(s.entries.every((e) => e.complete), isTrue);
    expect(s.packs['p1'], {'v': 21, 'm': 0, 'e': 1});
    expect(s.indexVaultMsgId, 7);
    expect(s.indexMirrorMsgId, isNull);
    expect(s.rolesSwapped, isTrue);
  });

  test('files whose mirror copy was incomplete are marked unfinished', () {
    final s = DriveState()
      ..vaultChatId = 100
      ..mirrorChatId = 200;
    s.entries.addAll([
      file('ok', [1], [11]),
      file('short', [2, 3], [12], parts: 2), // second part never mirrored
      file('hole', [4, 5], [14, 0], parts: 2), // second part lost
    ]);
    final r = promoteMirrorState(s);
    expect(r.lostFiles.toSet(), {'short.png', 'hole.png'});
    expect(s.entries.firstWhere((e) => e.id == 'ok').complete, isTrue);
    expect(s.entries.firstWhere((e) => e.id == 'short').vaultMsgIds, [12]);
    expect(s.entries.firstWhere((e) => e.id == 'hole').vaultMsgIds, [14]);
    expect(s.entries.firstWhere((e) => e.id == 'hole').complete, isFalse);
  });

  test('packs the mirror never had are dropped with their references', () {
    final s = DriveState()
      ..vaultChatId = 100
      ..mirrorChatId = 200;
    s.packs['gone'] = {'v': 30, 'm': 0, 'e': 0};
    final e = file('a', [1], [11])..thumbRef = ['gone', 0, 5];
    s.entries.add(e);
    promoteMirrorState(s);
    expect(s.packs, isEmpty);
    expect(e.thumbRef, isNull);
  });

  test('promoting twice swaps the roles back', () {
    final s = DriveState()
      ..vaultChatId = 1
      ..mirrorChatId = 2;
    promoteMirrorState(s);
    expect(s.rolesSwapped, isTrue);
    s.mirrorChatId = 3; // a new mirror was built
    promoteMirrorState(s);
    expect(s.rolesSwapped, isFalse);
  });

  test('clear forgets everything on this device', () {
    final s = DriveState()
      ..vaultChatId = 1
      ..mirrorChatId = 2
      ..recoveryStep = 'newMirror';
    s.entries.add(file('a', [1], [2]));
    s.folders.add('X');
    s.clear();
    expect(s.vaultChatId, isNull);
    expect(s.entries, isEmpty);
    expect(s.folders, isEmpty);
    expect(s.recoveryStep, '');
  });
}

void swapTests() {
  test('swapping roles trades both sides without losing anything', () {
    final s = DriveState()
      ..vaultChatId = 100
      ..mirrorChatId = 200
      ..mirrorJoined = true
      ..indexVaultMsgId = 5
      ..indexMirrorMsgId = 7;
    s.channels['photos'] = [101, 201];
    s.entries.add(file('a', [1, 2], [11, 12], parts: 2));
    s.packs['p'] = {'v': 20, 'm': 21, 'e': 1};

    swapRolesState(s);
    expect(s.vaultChatId, 200);
    expect(s.mirrorChatId, 100);
    expect(s.channels['photos'], [201, 101]);
    expect(s.entries.first.vaultMsgIds, [11, 12]);
    expect(s.entries.first.mirrorMsgIds, [1, 2]);
    expect(s.packs['p'], {'v': 21, 'm': 20, 'e': 1});
    expect(s.indexVaultMsgId, 7);
    expect(s.indexMirrorMsgId, 5);
    expect(s.rolesSwapped, isTrue);

    swapRolesState(s); // and back again
    expect(s.vaultChatId, 100);
    expect(s.entries.first.vaultMsgIds, [1, 2]);
    expect(s.rolesSwapped, isFalse);
  });

  test('a drive without a mirror can still be rebuilt from the index', () {
    final s = DriveState()
      ..vaultChatId = 100
      ..mirrorChatId = 0;
    s.entries.add(file('a', [1], []));
    final fresh = DriveState();
    mergeIndex(fresh, s.indexJson());
    expect(fresh.vaultChatId, 100);
    expect(fresh.mirrorJoined, isFalse);
    expect(fresh.entries, hasLength(1));
  });
}
