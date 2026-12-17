import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/entry_store.dart';
import 'package:path/path.dart' as p;

DriveEntry e(String id, {String name = 'a.jpg', bool complete = true}) => DriveEntry(
      id: id, name: name, folder: 'F', size: 10, sha256: 'h$id', parts: 1,
      uploadedAt: '2026-01-01T00:00:00Z', complete: complete, vaultMsgIds: [1], mirrorMsgIds: [2],
    );

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('gd_store_');
    DriveState.overrideDir = dir;
  });
  tearDown(() {
    DriveState.overrideDir = null;
    dir.deleteSync(recursive: true);
  });

  group('fingerprints', () {
    test('change when anything saved changes, and not otherwise', () {
      final a = e('1');
      final base = entryFingerprint(a);
      expect(entryFingerprint(e('1')), base);
      expect((e('1')..name = 'b.jpg').fingerprintDiffers(base), isTrue);
      expect((e('1')..favorite = true).fingerprintDiffers(base), isTrue);
      expect((e('1')..albums = ['x']).fingerprintDiffers(base), isTrue);
      expect((e('1')..complete = false).fingerprintDiffers(base), isTrue);
      expect((e('1')..mirrorMsgIds[0] = 99).fingerprintDiffers(base), isTrue);
      expect((e('1')..thumbRef = ['p', 1, 2]).fingerprintDiffers(base), isTrue);
      expect((e('1')..trashedAt = 'x').fingerprintDiffers(base), isTrue);
    });
  });

  group('the store', () {
    test('a journal brings back changes, additions and removals', () async {
      final s = EntryStore(dir);
      await s.fold([e('1'), e('2'), e('3')]);
      await s.append([e('2', name: 'renamed.jpg'), e('4')], ['3']);
      final back = await EntryStore(dir).load();
      expect({for (final x in back) x.id: x.name}, {'1': 'a.jpg', '2': 'renamed.jpg', '4': 'a.jpg'});
    });

    test('a line cut short by a crash is skipped, the rest is kept', () async {
      final s = EntryStore(dir);
      await s.fold([e('1')]);
      await s.append([e('2')], const []);
      File(p.join(dir.path, 'entries.journal')).writeAsStringSync('{"id":"3","na', mode: FileMode.append);
      final back = await EntryStore(dir).load();
      expect(back.map((x) => x.id).toSet(), {'1', '2'});
    });

    test('a journal left from before a fold can never put old data back', () async {
      final s = EntryStore(dir);
      await s.fold([e('1', name: 'old.jpg')]);
      await s.append([e('1', name: 'older-change.jpg')], const []);
      final journal = File(p.join(dir.path, 'entries.journal'));
      final stale = journal.readAsStringSync();
      // The fold writes a newer snapshot...
      await s.fold([e('1', name: 'newest.jpg')]);
      // ...and a crash left the old journal behind.
      journal.writeAsStringSync(stale);
      final back = await EntryStore(dir).load();
      expect(back.single.name, 'newest.jpg');
      expect(journal.existsSync(), isFalse);
    });

    test('folding is wanted only when the journal is large', () async {
      final s = EntryStore(dir);
      await s.fold(List.generate(10, (i) => e('$i')));
      await s.append([e('1')], const []);
      expect(s.needsFold(10), isFalse);
      for (var i = 0; i < 2100; i++) {
        s.journalLines++;
      }
      expect(s.needsFold(100), isTrue);
      expect(s.needsFold(100000), isFalse);
    });
  });

  group('saving the drive', () {
    test('saves only what changed, and loads everything back', () async {
      final s = DriveState()..deviceId = 'd';
      s.entries.addAll([for (var i = 0; i < 50; i++) e('$i')]);
      await s.save();
      s.entries[3].name = 'changed.jpg';
      s.entries.removeAt(10);
      s.entries.add(e('new'));
      await s.save();
      final journal = File(p.join(dir.path, 'entries.journal')).readAsLinesSync();
      // Header, the new file, the changed one and the removal.
      expect(journal.length, lessThan(6));
      final back = await DriveState.load();
      expect(back.entries.length, 50);
      expect(back.entries.any((x) => x.name == 'changed.jpg'), isTrue);
      expect(back.entries.any((x) => x.id == 'new'), isTrue);
      expect(back.entries.any((x) => x.id == '10'), isFalse);
    });

    test('what changed on this device is remembered as waiting to be sent', () async {
      final s = DriveState()..deviceId = 'd';
      s.entries.addAll([e('1'), e('2')]);
      await s.save();
      expect(s.pending, {'1', '2'});
      s.pending.clear();
      s.entries[0].favorite = true;
      await s.save();
      expect(s.pending, {'1'});
      final back = await DriveState.load();
      expect(back.pending, {'1'});
    });

    test('changes learned from Telegram are not sent back', () async {
      final s = DriveState()..deviceId = 'd';
      await s.save();
      s.pending.clear();
      s.suppressPending = true;
      s.entries.add(e('from-remote'));
      await s.save();
      s.suppressPending = false;
      expect(s.pending, isEmpty);
      expect((await DriveState.load()).entries.single.id, 'from-remote');
    });

    test('a drive saved by the older version is moved over, losing nothing', () async {
      File(p.join(dir.path, 'drive_state.json')).writeAsStringSync(jsonEncode({
        'vaultChatId': 7,
        'deviceId': 'old',
        'folders': ['A'],
        'entries': [e('1').toJson(), e('2').toJson()],
      }));
      final s = await DriveState.load();
      expect(s.entries.length, 2);
      expect(s.needFullIndex, isTrue);
      await s.save();
      expect(File(p.join(dir.path, 'entries.jsonl')).existsSync(), isTrue);
      final meta = jsonDecode(File(p.join(dir.path, 'drive_state.json')).readAsStringSync()) as Map;
      expect(meta.containsKey('entries'), isFalse);
      final again = await DriveState.load();
      expect(again.entries.map((x) => x.id).toSet(), {'1', '2'});
      expect(again.vaultChatId, 7);
      expect(again.folders, {'A'});
    });

    test('saves in a row never overlap or lose a change', () async {
      final s = DriveState()..deviceId = 'd';
      final saves = <Future<void>>[];
      for (var i = 0; i < 30; i++) {
        s.entries.add(e('$i'));
        saves.add(s.save());
      }
      await Future.wait(saves);
      expect((await DriveState.load()).entries.length, 30);
    });

    test('clearing the drive removes the saved files', () async {
      final s = DriveState()..deviceId = 'd';
      s.entries.add(e('1'));
      await s.save();
      s.clear();
      await s.save();
      expect((await DriveState.load()).entries, isEmpty);
    });
  });
}

extension on DriveEntry {
  bool fingerprintDiffers(int other) => entryFingerprint(this) != other;
}
