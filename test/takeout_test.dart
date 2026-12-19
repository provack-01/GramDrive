import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/import/takeout.dart';

void main() {
  group('finding the JSON file of a picture', () {
    test('the old and the new naming', () {
      final idx = SidecarIndex([
        'IMG_1.jpg.json',
        'IMG_2.jpg.supplemental-metadata.json',
      ]);
      expect(idx.find('IMG_1.jpg'), 'IMG_1.jpg.json');
      expect(idx.find('IMG_2.jpg'), 'IMG_2.jpg.supplemental-metadata.json');
      expect(idx.find('IMG_3.jpg'), isNull);
    });

    test('shortened "supplemental-metadata"', () {
      final idx = SidecarIndex([
        'IMG_1.jpg.supplemental-meta.json',
        'IMG_2.jpg.supplemental-metad.json',
        'IMG_3.jpg.s.json',
      ]);
      expect(idx.find('IMG_1.jpg'), isNotNull);
      expect(idx.find('IMG_2.jpg'), isNotNull);
      expect(idx.find('IMG_3.jpg'), isNotNull);
    });

    test('numbered copies: IMG(1).jpg goes with IMG.jpg(1).json', () {
      final idx = SidecarIndex([
        'IMG_1.jpg.json',
        'IMG_1.jpg(1).json',
        'IMG_2.jpg.supplemental-metadata(1).json',
      ]);
      expect(idx.find('IMG_1.jpg'), 'IMG_1.jpg.json');
      expect(idx.find('IMG_1(1).jpg'), 'IMG_1.jpg(1).json');
      expect(idx.find('IMG_2(1).jpg'), 'IMG_2.jpg.supplemental-metadata(1).json');
      // A numbered copy must never take the original's file.
      expect(idx.find('IMG_2(1).jpg'), isNot('IMG_2.jpg.json'));
    });

    test('edited copies share the original JSON', () {
      final idx = SidecarIndex(['IMG_1.jpg.supplemental-metadata.json']);
      expect(idx.find('IMG_1-edited.jpg'), 'IMG_1.jpg.supplemental-metadata.json');
      expect(idx.find('IMG_1-edit.jpg'), 'IMG_1.jpg.supplemental-metadata.json');
    });

    test('very long names are cut at 46 characters', () {
      final long = 'PXL_20230101_123456789.RAW-02.MP.COVER.long.name.jpg';
      expect(long.length, greaterThan(46));
      final idx = SidecarIndex(['${long.substring(0, 46)}.json']);
      expect(idx.find(long), isNotNull);
    });
  });

  group('reading the JSON', () {
    test('date taken, star and archived', () {
      final i = parseSidecar(
          '{"title":"a.jpg","photoTakenTime":{"timestamp":"1609459200"},"favorited":true,"archived":true}')!;
      expect(i.takenAt, DateTime.utc(2021, 1, 1));
      expect(i.favorite, isTrue);
      expect(i.archived, isTrue);
    });

    test('falls back to the creation time, ignores zero, survives rubbish', () {
      final i = parseSidecar(
          '{"photoTakenTime":{"timestamp":"0"},"creationTime":{"timestamp":"1609459200"}}')!;
      expect(i.takenAt, DateTime.utc(2021, 1, 1));
      expect(i.favorite, isFalse);
      expect(parseSidecar('not json'), isNull);
      expect(parseSidecar('[]'), isNull);
    });
  });

  group('folders', () {
    test('year folders and albums', () {
      expect(isYearFolder('Photos from 2021'), isTrue);
      expect(isYearFolder('Fotos von 2019'), isTrue);
      expect(isYearFolder('Goa trip 2021'), isFalse);
      expect(isYearFolder('Family'), isFalse);
    });

    test('the export wrapper is cut off', () {
      expect(insideProduct('Takeout/Google Photos/Family/a.jpg'.split('/')), ['Family', 'a.jpg']);
      expect(insideProduct('Google Photos/Photos from 2020/a.jpg'.split('/')),
          ['Photos from 2020', 'a.jpg']);
      expect(insideProduct('Takeout/Google Fotos/Familie/a.jpg'.split('/')), ['Familie', 'a.jpg']);
      expect(insideProduct('Family/a.jpg'.split('/')), ['Family', 'a.jpg']);
    });
  });

  group('the plan', () {
    const base = 'Takeout/Google Photos';
    final jan = DateTime.utc(2021, 1, 15, 12);
    final info = SidecarInfo(takenAt: jan, favorite: true);

    test('a picture in the year folder and an album is stored once, in the album too', () {
      final files = [
        const ExportFile('$base/Photos from 2021/a.jpg', 100),
        const ExportFile('$base/Goa trip/a.jpg', 100),
        const ExportFile('$base/Photos from 2021/b.jpg', 50),
      ];
      final plan = planTakeout(files, {
        '$base/Photos from 2021/a.jpg': info,
        '$base/Goa trip/a.jpg': info,
      });
      expect(plan.files.length, 2);
      expect(plan.duplicates, 1);
      final a = plan.files.firstWhere((f) => f.name == 'a.jpg');
      expect(a.source, '$base/Photos from 2021/a.jpg');
      expect(a.albums, ['Goa trip']);
      expect(a.favorite, isTrue);
      expect(a.folder, startsWith('Google Photos/2021/'));
      expect(plan.favorites, 1);
      expect(plan.albums, {'Goa trip'});
      expect(plan.withoutDate, 1); // b.jpg had no JSON
      expect(plan.bytes, 150);
    });

    test('different pictures with one name are kept apart', () {
      final files = [
        const ExportFile('$base/Photos from 2020/a.jpg', 100),
        const ExportFile('$base/Photos from 2021/a.jpg', 200),
      ];
      final plan = planTakeout(files, const {});
      expect(plan.files.length, 2);
      expect(plan.duplicates, 0);
    });

    test('JSON, html and system files are not imported', () {
      final plan = planTakeout([
        const ExportFile('$base/Family/a.jpg', 1),
        const ExportFile('$base/Family/a.jpg.json', 1),
        const ExportFile('$base/Family/metadata.json', 1),
        const ExportFile('Takeout/archive_browser.html', 1),
      ], const {});
      expect(plan.files.map((f) => f.name), ['a.jpg']);
    });

    test('a year-only layout when months are off', () {
      final plan = planTakeout(
          [const ExportFile('$base/Photos from 2021/a.jpg', 1)], {'$base/Photos from 2021/a.jpg': info},
          byMonth: false);
      expect(plan.files.single.folder, 'Google Photos/2021');
    });

    test('a plain folder keeps its structure', () {
      final plan = planFolder([
        ExportFile('Documents/Tax/2020.pdf', 10, modified: DateTime(2020, 5, 1)),
        const ExportFile('Documents/desktop.ini', 1),
        const ExportFile('readme.txt', 2),
      ], root: 'OneDrive');
      expect(plan.files.map((f) => f.folder), ['OneDrive/Documents/Tax', 'OneDrive']);
      expect(plan.files.first.takenAt, DateTime(2020, 5, 1));
    });

    test('recognises a Takeout export', () {
      final files = [
        for (var i = 0; i < 4; i++) ...[
          ExportFile('Takeout/Google Photos/A/$i.jpg', 1),
          ExportFile('Takeout/Google Photos/A/$i.jpg.json', 1),
        ],
      ];
      expect(looksLikeTakeout(files), isTrue);
      expect(looksLikeTakeout([const ExportFile('a/b.pdf', 1)]), isFalse);
    });
  });
}
