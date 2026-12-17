import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/offline_store.dart';

DriveEntry e(String id, {String folder = '', int parts = 1}) => DriveEntry(
      id: id, name: '$id.jpg', folder: folder, size: 10, sha256: id, parts: parts,
      uploadedAt: '2026-01-01T00:00:00', complete: true,
    );

void main() {
  late Directory dir;
  late OfflineStore s;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('gd_offline_');
    s = OfflineStore(dir);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('folders include everything inside, and nothing that only looks similar', () {
    expect(OfflineStore.inFolder('Trips/Goa', 'Trips'), isTrue);
    expect(OfflineStore.inFolder('Trips', 'Trips'), isTrue);
    expect(OfflineStore.inFolder('Tripsy', 'Trips'), isFalse);
    expect(OfflineStore.inFolder('Anything', ''), isTrue);
    s.folders.add('Trips');
    s.files.add('x');
    expect(s.isWanted(e('a', folder: 'Trips/Goa')), isTrue);
    expect(s.isWanted(e('x')), isTrue);
    expect(s.isWanted(e('b', folder: 'Other')), isFalse);
  });

  test('a file counts as kept only once every part is there', () async {
    final a = e('a', parts: 2);
    expect(s.readablePart(a, 0), isNull);
    s.partFile('a', 0).writeAsStringSync('12345');
    s.partFile('a', 1).writeAsStringSync('678');
    expect(s.readablePart(a, 0), isNull); // not marked finished yet
    await s.markComplete(a);
    expect(s.readablePart(a, 1), isNotNull);
    expect(s.usedBytes, 8);
    expect(s.isComplete('a'), isTrue);
  });

  test('the list survives a restart', () async {
    s.files.add('a');
    s.folders.add('Trips');
    s.partFile('a', 0).writeAsStringSync('xx');
    await s.markComplete(e('a'));
    final again = OfflineStore(dir);
    await again.load();
    expect(again.files, {'a'});
    expect(again.folders, {'Trips'});
    expect(again.usedBytes, 2);
  });

  test('removing a file deletes its parts', () async {
    s.partFile('a', 0).writeAsStringSync('xx');
    s.partFile('ab', 0).writeAsStringSync('yy');
    s.files.add('a');
    await s.markComplete(e('a'));
    await s.remove(['a']);
    expect(s.partFile('a', 0).existsSync(), isFalse);
    // A file whose name merely starts the same is left alone.
    expect(s.partFile('ab', 0).existsSync(), isTrue);
    expect(s.isComplete('a'), isFalse);
  });

  test('clean-up removes copies of deleted files and unfinished leftovers', () async {
    s.partFile('keep', 0).writeAsStringSync('k');
    s.partFile('gone', 0).writeAsStringSync('g');
    s.partFile('half', 0).writeAsStringSync('h');
    await s.markComplete(e('keep'));
    await s.markComplete(e('gone'));
    final removed = await s.cleanUp({'keep', 'half'});
    expect(removed, greaterThanOrEqualTo(2));
    expect(s.partFile('keep', 0).existsSync(), isTrue);
    expect(s.partFile('gone', 0).existsSync(), isFalse);
    expect(s.partFile('half', 0).existsSync(), isFalse);
  });

  test('remove everything', () async {
    s.partFile('a', 0).writeAsStringSync('xx');
    s.files.add('a');
    s.folders.add('F');
    await s.markComplete(e('a'));
    await s.removeAll();
    expect(s.usedBytes, 0);
    expect(s.files, isEmpty);
    expect(s.folders, isEmpty);
    expect(s.partFile('a', 0).existsSync(), isFalse);
  });
}
