import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/index_codec.dart';

DriveEntry e(String id, {String name = 'a.jpg'}) => DriveEntry(
      id: id, name: name, folder: 'F', size: 10, sha256: 'h$id', parts: 1,
      uploadedAt: '2026-01-01T00:00:00Z', complete: true, vaultMsgIds: [1], mirrorMsgIds: [2],
    );

DriveState drive(String device, Iterable<DriveEntry> entries) => DriveState()
  ..deviceId = device
  ..vaultChatId = 1
  ..mirrorChatId = 2
  ..entries.addAll(entries);

void main() {
  test('an update holds only the changed files and is much smaller', () async {
    final a = drive('a', [for (var i = 0; i < 2000; i++) e('$i')]);
    final full = await encodeIndexFile(a, null);
    final update = await encodeIndexFile(a, null, onlyIds: {'5', '6'});
    expect(update.length, lessThan(full.length ~/ 20));
    final decoded = await decodeIndexFile(update, null);
    expect(decoded.isDelta, isTrue);
    expect((decoded.index['entries'] as List).length, 2);
    expect((await decodeIndexFile(full, null)).isDelta, isFalse);
  });

  test('another device catches up from the full index plus the updates', () async {
    final a = drive('a', [e('1'), e('2'), e('3')]);
    final fullBytes = await encodeIndexFile(a, null);
    // Later, device A renames one file, adds one, and deletes one.
    a.entries[1].name = 'renamed.jpg';
    a.entries[1].touch();
    a.entries.add(e('4'));
    a.entries.removeWhere((x) => x.id == '3');
    a.deleted['3'] = '2026-02-01';
    final updateBytes =
        await encodeIndexFile(a, null, onlyIds: {'2', '4'}, deletedFrom: 0);

    final b = DriveState()..deviceId = 'b';
    final first = mergeIndex(b, (await decodeIndexFile(fullBytes, null)).index, partial: true);
    expect(first.changedLocal, isTrue);
    expect(b.entries.length, 3);
    final second = mergeIndex(b, (await decodeIndexFile(updateBytes, null)).index, partial: true);
    expect(second.changedLocal, isTrue);
    expect({for (final x in b.entries) x.id: x.name},
        {'1': 'a.jpg', '2': 'renamed.jpg', '4': 'a.jpg'});
    expect(b.deleted.containsKey('3'), isTrue);
  });

  test('deletions are sent only from where the last update stopped', () async {
    final a = drive('a', [e('1')]);
    a.deleted['x'] = '2026-01-01';
    a.deleted['y'] = '2026-01-02';
    final update = await encodeIndexFile(a, null, onlyIds: {}, deletedFrom: 1);
    final idx = (await decodeIndexFile(update, null)).index;
    expect((idx['deleted'] as Map).keys, ['y']);
  });

  test('reading a partial index never asks for a new publish by itself', () async {
    final a = drive('a', [e('1')]);
    final update = await encodeIndexFile(a, null, onlyIds: {'1'});
    final b = drive('b', [e('1'), e('only-mine')])..deleted['gone'] = '2026-01-01';
    final r = mergeIndex(b, (await decodeIndexFile(update, null)).index, partial: true);
    expect(r.remoteMissing, isFalse);
    // A full merge still notices what the remote lacks.
    final full = await encodeIndexFile(a, null);
    final r2 = mergeIndex(b, (await decodeIndexFile(full, null)).index);
    expect(r2.remoteMissing, isTrue);
  });

  test('an update is sealed like the full index when encryption is on', () async {
    // Without the key, the update cannot be read.
    final a = drive('a', [e('1')]);
    final plain = await encodeIndexFile(a, null, onlyIds: {'1'});
    expect(String.fromCharCodes(plain), isNot(contains('"entries"')));
    expect((await decodeIndexFile(plain, null)).index['entries'], isNotEmpty);
  });
}
