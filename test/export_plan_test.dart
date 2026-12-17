import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/auto_file.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/export/export_plan.dart';

DriveEntry e(String id, String name, {String folder = '', String? trashed, String? sup, bool complete = true}) =>
    DriveEntry(
      id: id, name: name, folder: folder, size: 5, sha256: 'h$id', parts: 1,
      uploadedAt: '2026-01-01T00:00:00', complete: complete, trashedAt: trashed, supersededAt: sup,
    );

void main() {
  group('safe names', () {
    test('forbidden characters, reserved names, dots and length', () {
      expect(safeSegment('a<b>c:d"e|f?g*h.txt'), 'a_b_c_d_e_f_g_h.txt');
      expect(safeSegment('CON'), '_CON');
      expect(safeSegment('nul.txt'), '_nul.txt');
      expect(safeSegment('report. '), 'report');
      expect(safeSegment('...'), '_');
      expect(safeSegment(''), '_');
      final long = '${'x' * 200}.jpeg';
      final cut = safeSegment(long);
      expect(cut.length, 100);
      expect(cut.endsWith('.jpeg'), isTrue);
    });
  });

  group('the plan', () {
    test('keeps folders, skips the Trash, versions and unfinished files', () {
      final plan = planExport([
        e('1', 'a.jpg', folder: '2026/03 March'),
        e('2', 'b.jpg', trashed: '2026-02-01'),
        e('3', 'c.jpg', sup: '2026-02-01'),
        e('4', 'd.jpg', complete: false),
        e('5', 'top.txt'),
      ]);
      expect(plan.map((i) => i.relPath), ['top.txt', '2026/03 March/a.jpg']);
    });

    test('names that collide, even by letter case, are numbered', () {
      final plan = planExport([
        e('1', 'Photo.jpg', folder: 'A'),
        e('2', 'photo.JPG', folder: 'A'),
        e('3', 'a/b.jpg'),
        e('4', 'a_b.jpg'),
      ]);
      final paths = plan.map((i) => i.relPath).toList();
      expect(paths.toSet().length, 4);
      expect(paths.where((p) => p.toLowerCase().startsWith('a/photo')).length, 2);
      expect(paths.any((p) => p.contains('(2)')), isTrue);
    });

    test('one folder only, with everything inside it', () {
      final plan = planExport([
        e('1', 'a.jpg', folder: 'Trips'),
        e('2', 'b.jpg', folder: 'Trips/Goa'),
        e('3', 'c.jpg', folder: 'Tripsy'),
        e('4', 'd.jpg'),
      ], folder: 'Trips');
      expect(plan.map((i) => i.relPath), ['Trips/a.jpg', 'Trips/Goa/b.jpg']);
    });

    test('the list files are readable by normal tools', () {
      final plan = planExport([e('1', 'a, "b".jpg', folder: 'F')..albums = ['Say "hi"', 'Trip']]);
      // The quote is not allowed in a file name, so it becomes an underscore.
      expect(plan.single.relPath, 'F/a, _b_.jpg');
      expect(manifestCsv(plan), contains('"F/a, _b_.jpg",5,h1,'));
      expect(manifestCsv(plan), contains('"Say ""hi""; Trip"'));
      expect(sha256Sums(plan), 'h1 *F/a, _b_.jpg\n');
      expect(sha256Sums(const []), '');
    });
  });

  group('filing new uploads by date', () {
    final march = DateTime.utc(2026, 3, 9, 12);

    test('off leaves the folder alone', () {
      expect(folderForUpload(mode: AutoFileMode.off, isMedia: true, taken: march, into: 'Trips'), 'Trips');
    });

    test('pictures only, or everything', () {
      expect(folderForUpload(mode: AutoFileMode.media, isMedia: true, taken: march, into: ''),
          '2026/03 March');
      expect(folderForUpload(mode: AutoFileMode.media, isMedia: false, taken: march, into: 'Docs'),
          'Docs');
      expect(folderForUpload(mode: AutoFileMode.all, isMedia: false, taken: march, into: 'Docs'),
          'Docs/2026/03 March');
    });

    test('no date means no filing; the saved setting is read safely', () {
      expect(folderForUpload(mode: AutoFileMode.all, isMedia: true, taken: null, into: 'X'), 'X');
      expect(autoFileModeOf('media'), AutoFileMode.media);
      expect(autoFileModeOf('nonsense'), AutoFileMode.off);
      expect(autoFileModeOf(null), AutoFileMode.off);
    });
  });
}
