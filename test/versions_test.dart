import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/index_codec.dart';
import 'package:gramdrive/drive/versions.dart';

DriveEntry file(String id, String sha, {String name = 'report.docx', String folder = 'Work', String at = '2026-01-01T00:00:00Z'}) =>
    DriveEntry(
      id: id, name: name, folder: folder, size: 100, sha256: sha, parts: 1,
      uploadedAt: at, complete: true,
    );

void main() {
  late DriveState s;
  setUp(() => s = DriveState());

  test('a changed file with the same name becomes a new version', () {
    final v1 = file('1', 'aaa', at: '2026-01-01T00:00:00Z');
    s.entries.add(v1);
    final v2 = file('2', 'bbb', at: '2026-02-01T00:00:00Z');
    s.entries.add(v2);
    final replaced = linkVersion(s, v2);
    expect(replaced, same(v1));
    expect(v2.lineage, v1.lineage);
    expect(v1.supersededAt, isNotNull);
    expect(v2.supersededAt, isNull);
    expect(versionsOf(s, v2).map((e) => e.id), ['2', '1']);
  });

  test('the same content, another name, or another folder is not a version', () {
    final v1 = file('1', 'aaa');
    s.entries.add(v1);
    for (final other in [
      file('2', 'aaa'), // same content
      file('3', 'bbb', name: 'other.docx'), // different name
      file('4', 'bbb', folder: 'Home'), // different folder
    ]) {
      s.entries.add(other);
      expect(linkVersion(s, other), isNull);
      expect(other.lineage, other.id);
    }
    expect(v1.supersededAt, isNull);
  });

  test('a file in the Trash is not replaced', () {
    final v1 = file('1', 'aaa')..trashedAt = '2026-01-02T00:00:00Z';
    s.entries.add(v1);
    final v2 = file('2', 'bbb');
    s.entries.add(v2);
    expect(linkVersion(s, v2), isNull);
  });

  test('only the newest five earlier versions are kept', () {
    DriveEntry? current;
    for (var i = 1; i <= 8; i++) {
      final e = file('$i', 'sha$i', at: '2026-01-0${i}T00:00:00Z');
      s.entries.add(e);
      linkVersion(s, e);
      current = e;
    }
    expect(versionsOf(s, current!), hasLength(8));
    // 7 earlier versions: keep 5, so the 2 oldest go.
    expect(versionsToPrune(s, current.lineage, 5), ['2', '1']);
    expect(versionsToPrune(s, current.lineage, 10), isEmpty);
  });

  test('restoring an earlier version swaps it in and loses nothing', () {
    final v1 = file('1', 'aaa', at: '2026-01-01T00:00:00Z');
    final v2 = file('2', 'bbb', at: '2026-02-01T00:00:00Z');
    s.entries.addAll([v1, v2]);
    linkVersion(s, v2);

    expect(restoreVersion(s, '1'), isTrue);
    expect(v1.supersededAt, isNull); // v1 is current again
    expect(v2.supersededAt, isNotNull); // v2 is kept as an earlier version
    expect(versionsOf(s, v1).map((e) => e.id), ['1', '2']);
    expect(s.entries, hasLength(2)); // nothing was deleted
  });

  test('a restored version takes the name and folder the file has now', () {
    final v1 = file('1', 'aaa', name: 'old-name.docx', folder: 'Old');
    final v2 = file('2', 'bbb', name: 'new-name.docx', folder: 'New');
    v1.lineage = 'L';
    v2.lineage = 'L';
    v1.supersededAt = '2026-01-05T00:00:00Z';
    s.entries.addAll([v1, v2]);
    restoreVersion(s, '1');
    expect(v1.name, 'new-name.docx');
    expect(v1.folder, 'New');
  });

  test('restoring the current version, or an unknown one, does nothing', () {
    final v1 = file('1', 'aaa');
    s.entries.add(v1);
    expect(restoreVersion(s, '1'), isFalse);
    expect(restoreVersion(s, 'nope'), isFalse);
  });

  test('versions survive saving, and merge between two devices', () {
    final v1 = file('1', 'aaa', at: '2026-01-01T00:00:00Z');
    final v2 = file('2', 'bbb', at: '2026-02-01T00:00:00Z');
    s.entries.addAll([v1, v2]);
    linkVersion(s, v2);

    // The phone has the same files but has not seen the replacement.
    final phone = DriveState()
      ..vaultChatId = 1
      ..mirrorChatId = 0;
    phone.entries.add(file('1', 'aaa', at: '2026-01-01T00:00:00Z'));

    mergeIndex(phone, (s..vaultChatId = 1..mirrorChatId = 0).indexJson());
    final seen = phone.entries.firstWhere((e) => e.id == '1');
    expect(seen.supersededAt, isNotNull);
    expect(seen.lineage, v1.lineage);
    expect(phone.entries.map((e) => e.id).toSet(), {'1', '2'});
    expect(versionsOf(phone, seen).first.id, '2');
  });

  test('old saved files without version fields load as their own lineage', () {
    final e = DriveEntry.fromJson({
      'id': 'x', 'name': 'a', 'folder': '', 'size': 1, 'sha256': 's',
      'parts': 1, 'uploadedAt': '2026-01-01T00:00:00Z',
      'vaultMsgIds': <int>[], 'mirrorMsgIds': <int>[],
    });
    expect(e.lineage, 'x');
    expect(e.supersededAt, isNull);
  });

  test('two devices that each uploaded a new version end with one current', () {
    // Both started from version 1, and each made its own newer version.
    final v1 = file('1', 'aaa', at: '2026-01-01T00:00:00Z');
    final pcNew = file('2', 'bbb', at: '2026-02-01T00:00:00Z');
    final phoneNew = file('3', 'ccc', at: '2026-02-02T00:00:00Z');
    pcNew.lineage = v1.lineage;
    phoneNew.lineage = v1.lineage;

    final pc = DriveState()
      ..vaultChatId = 1
      ..mirrorChatId = 0;
    pc.entries.addAll([v1..supersededAt = '2026-02-01T00:00:00Z', pcNew]);
    final phone = DriveState()
      ..vaultChatId = 1
      ..mirrorChatId = 0;
    phone.entries.addAll([
      file('1', 'aaa', at: '2026-01-01T00:00:00Z')
        ..lineage = v1.lineage
        ..supersededAt = '2026-02-02T00:00:00Z',
      phoneNew,
    ]);

    mergeIndex(pc, phone.indexJson());
    final current = pc.entries.where((e) => e.supersededAt == null).toList();
    expect(current.map((e) => e.id), ['3']); // the newest wins
    expect(pc.entries, hasLength(3)); // all three are kept
    expect(versionsOf(pc, current.first).map((e) => e.id), ['3', '2', '1']);
  });
}
