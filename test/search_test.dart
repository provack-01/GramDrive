import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/search.dart';

String kind(String n) => n.endsWith('.jpg') ? 'photos' : n.endsWith('.mp4') ? 'videos' : 'docs';

DriveEntry e(String name, {String folder = '', int size = 100, String taken = '2026-06-01T12:00:00',
    bool fav = false, List<String> albums = const [], List<int> mirror = const [1]}) =>
    DriveEntry(
      id: name, name: name, folder: folder, size: size, sha256: name, parts: 1,
      uploadedAt: '2026-01-01T00:00:00', takenAt: taken, complete: true, favorite: fav,
      albums: albums.toList(), mirrorMsgIds: mirror.toList(),
    );

final now = DateTime(2026, 6, 15);

bool ok(DriveEntry x, SearchFilter f, {bool mirror = true}) =>
    matchesFilter(x, f, kindOf: kind, now: now, mirrorExpected: mirror);

void main() {
  group('text', () {
    test('every word must be found, in the folder, name or albums', () {
      final x = e('IMG_001.jpg', folder: 'Trips/Goa', albums: ['Family']);
      expect(matchesText(x, 'goa'), isTrue);
      expect(matchesText(x, 'goa family'), isTrue);
      expect(matchesText(x, 'goa img'), isTrue);
      expect(matchesText(x, 'goa paris'), isFalse);
      expect(matchesText(x, '  '), isTrue);
      expect(matchesText(x, 'GOA'), isTrue);
    });

    test('a year matches when the picture was taken then', () {
      final x = e('a.jpg', taken: '2023-05-05T10:00:00');
      expect(matchesText(x, '2023'), isTrue);
      expect(matchesText(x, '2022'), isFalse);
    });
  });

  group('filters', () {
    test('nothing active matches everything', () {
      expect(SearchFilter().active, isFalse);
      expect(ok(e('a.jpg'), SearchFilter()), isTrue);
    });

    test('type, star, size and album', () {
      expect(ok(e('a.jpg'), SearchFilter(kinds: {'videos'})), isFalse);
      expect(ok(e('a.mp4'), SearchFilter(kinds: {'videos', 'photos'})), isTrue);
      expect(ok(e('a.jpg'), SearchFilter(starredOnly: true)), isFalse);
      expect(ok(e('a.jpg', fav: true), SearchFilter(starredOnly: true)), isTrue);
      expect(ok(e('a.jpg', size: 20 * 1024 * 1024), SearchFilter(size: SizeFilter.over10)), isTrue);
      expect(ok(e('a.jpg', size: 5 * 1024 * 1024), SearchFilter(size: SizeFilter.over10)), isFalse);
      expect(ok(e('a.jpg', albums: ['Trip']), SearchFilter(album: 'Trip')), isTrue);
      expect(ok(e('a.jpg'), SearchFilter(album: 'Trip')), isFalse);
    });

    test('dates', () {
      final f = SearchFilter(date: DateFilter.month);
      expect(ok(e('a.jpg', taken: '2026-06-01T00:00:00'), f), isTrue);
      expect(ok(e('b.jpg', taken: '2026-03-01T00:00:00'), f), isFalse);
      expect(ok(e('c.jpg', taken: '2025-08-01T00:00:00'), SearchFilter(date: DateFilter.year)), isTrue);
      expect(ok(e('d.jpg', taken: '2024-08-01T00:00:00'), SearchFilter(date: DateFilter.year)), isFalse);
    });

    test('only files that are not in both accounts', () {
      final f = SearchFilter(oneCopyOnly: true);
      expect(ok(e('a.jpg', mirror: const []), f), isTrue);
      expect(ok(e('b.jpg'), f), isFalse);
      // Without a mirror account, nothing counts as missing there.
      expect(ok(e('a.jpg', mirror: const []), f, mirror: false), isFalse);
    });

    test('counting and clearing', () {
      final f = SearchFilter(kinds: {'photos'}, starredOnly: true, size: SizeFilter.over100);
      expect(f.count, 3);
      f.clear();
      expect(f.active, isFalse);
    });
  });
}
