import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/duplicates.dart';

DriveEntry e(
  String id, {
  String sha = 'aaa',
  int size = 100,
  String name = 'a.jpg',
  String folder = '',
  bool complete = true,
  String? trashed,
  String? superseded,
  bool fav = false,
  List<String> albums = const [],
  bool encrypted = false,
  String uploaded = '2026-01-01T00:00:00',
  List<int> mirror = const [1],
}) =>
    DriveEntry(
      id: id,
      name: name,
      folder: folder,
      size: size,
      sha256: sha,
      parts: 1,
      uploadedAt: uploaded,
      complete: complete,
      trashedAt: trashed,
      supersededAt: superseded,
      favorite: fav,
      albums: albums.toList(),
      encrypted: encrypted,
      mirrorMsgIds: mirror.toList(),
      vaultMsgIds: [1],
    );

void main() {
  test('same contents in different folders and names are found', () {
    final g = findDuplicates([
      e('1', name: 'IMG_1.jpg', folder: 'Phone backup'),
      e('2', name: 'copy of IMG_1.jpg', folder: 'Old'),
      e('3', sha: 'bbb'),
    ]);
    expect(g.length, 1);
    expect(g.single.items.map((x) => x.id).toSet(), {'1', '2'});
    expect(g.single.extras.length, 1);
  });

  test('the same hash with a different size is not a duplicate', () {
    expect(findDuplicates([e('1'), e('2', size: 101)]), isEmpty);
  });

  test('the Trash, old versions, empty and unfinished files are left out', () {
    expect(
      findDuplicates([
        e('1'),
        e('2', trashed: '2026-02-01'),
        e('3', superseded: '2026-02-01'),
        e('4', complete: false),
      ]),
      isEmpty,
    );
    expect(findDuplicates([e('1', size: 0), e('2', size: 0)]), isEmpty);
    expect(findDuplicates([e('1', sha: ''), e('2', sha: '')]), isEmpty);
  });

  test('the copy with a star, albums and the mirror is kept', () {
    final g = findDuplicates([
      e('plain'),
      e('starred', fav: true, albums: ['Trip']),
      e('nomirror', mirror: const []),
    ]).single;
    expect(g.keeper.id, 'starred');
    expect(g.extras.map((x) => x.id).toSet(), {'plain', 'nomirror'});
  });

  test('ties go to the oldest copy, and the order is stable', () {
    final a = findDuplicates([
      e('new', uploaded: '2026-03-01'),
      e('old', uploaded: '2026-01-01'),
    ]).single;
    expect(a.keeper.id, 'old');
    final b = findDuplicates([
      e('old', uploaded: '2026-01-01'),
      e('new', uploaded: '2026-03-01'),
    ]).single;
    expect(b.keeper.id, 'old');
  });

  test('an encrypted copy is preferred over a plain one', () {
    final g = findDuplicates([e('plain'), e('sealed', encrypted: true)]).single;
    expect(g.keeper.id, 'sealed');
  });

  test('nothing set on any copy is lost when merging', () {
    final g = findDuplicates([
      e('1', fav: true, albums: ['Trip']),
      e('2', albums: ['Family', 'Trip']),
      e('3'),
    ]).single;
    final m = mergedMeta(g);
    expect(m.favorite, isTrue);
    expect(m.albums, ['Family', 'Trip']);
  });

  test('the groups that free most come first', () {
    final g = findDuplicates([
      e('a1', sha: 'a', size: 10), e('a2', sha: 'a', size: 10),
      e('b1', sha: 'b', size: 500), e('b2', sha: 'b', size: 500),
      e('b3', sha: 'b', size: 500),
    ]);
    expect(g.first.sha256, 'b');
    expect(g.first.extraBytes, 1000);
  });

  test('the keeper can be changed', () {
    final g = findDuplicates([e('1'), e('2')]).single;
    g.keeper = g.items.firstWhere((x) => x.id != g.keeper.id);
    expect(g.extras.length, 1);
    expect(g.extras.single.id, isNot(g.keeper.id));
  });
}
