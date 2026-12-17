import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/import/importer.dart';
import 'package:gramdrive/import/sources.dart';
import 'package:gramdrive/import/takeout.dart';
import 'package:path/path.dart' as p;

String sidecar(int ts, {bool fav = false}) =>
    '{"title":"x","photoTakenTime":{"timestamp":"$ts"},"favorited":$fav}';

void makeZip(String path, Map<String, String> files) {
  final a = Archive();
  files.forEach((name, text) => a.addFile(ArchiveFile.string(name, text)));
  File(path).writeAsBytesSync(ZipEncoder().encode(a));
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('gd_import_'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('an export split over two ZIPs: pictures in one, their JSON in the other', () async {
    const base = 'Takeout/Google Photos';
    final z1 = p.join(dir.path, 'takeout-001.zip');
    final z2 = p.join(dir.path, 'takeout-002.zip');
    makeZip(z1, {
      '$base/Photos from 2021/a.jpg': 'AAAA',
      '$base/Trip/a.jpg': 'AAAA',
      '$base/Photos from 2021/b.jpg': 'BB',
    });
    makeZip(z2, {
      '$base/Photos from 2021/a.jpg.supplemental-metadata.json': sidecar(1609459200, fav: true),
      '$base/Trip/a.jpg.supplemental-metadata.json': sidecar(1609459200, fav: true),
      '$base/Photos from 2021/b.jpg.json': sidecar(1612137600),
      '$base/Trip/metadata.json': '{"title":"Trip"}',
    });
    final source = CombinedSource([ZipSource(z1), ZipSource(z2)]);
    final files = await source.list();
    expect(looksLikeTakeout(files), isTrue);
    final infos = await readSidecars(source, files);
    final plan = planTakeout(files, infos);
    expect(plan.files.length, 2);
    final a = plan.files.firstWhere((f) => f.name == 'a.jpg');
    expect(a.albums, ['Trip']);
    expect(a.favorite, isTrue);
    expect(a.folder, 'Google Photos/2021/01 January');
    expect(plan.duplicates, 1);

    // The file really comes out of the ZIP, byte for byte.
    final out = File(p.join(dir.path, 'out', 'a.jpg'));
    await source.extractTo(a.source, out);
    expect(out.readAsStringSync(), 'AAAA');
    await source.close();
  });

  test('a folder is read in place, and ZIP paths cannot climb out', () async {
    Directory(p.join(dir.path, 'docs', 'sub')).createSync(recursive: true);
    File(p.join(dir.path, 'docs', 'sub', 'x.txt')).writeAsStringSync('hi');
    final folder = FolderSource(p.join(dir.path, 'docs'));
    final files = await folder.list();
    expect(files.map((f) => f.path), ['sub/x.txt']);
    expect(folder.localFile('sub/x.txt')!.existsSync(), isTrue);

    final z = p.join(dir.path, 'evil.zip');
    makeZip(z, {'../evil.txt': 'no', 'ok/fine.txt': 'yes'});
    final zip = ZipSource(z);
    final listed = await zip.list();
    expect(listed.map((f) => f.path), ['ok/fine.txt']);
    await zip.close();
  });
}
