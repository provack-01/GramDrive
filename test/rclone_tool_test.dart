import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/import/rclone_tool.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late RcloneTool tool;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('gd_rclone_');
    File(p.join(dir.path, 'top.txt')).writeAsStringSync('top');
    Directory(p.join(dir.path, 'Pictures', '2020')).createSync(recursive: true);
    File(p.join(dir.path, 'Pictures', '2020', 'a b.jpg')).writeAsStringSync('picture');
    File(p.join(dir.path, 'Pictures', 'c.png')).writeAsStringSync('png');
    Directory(p.join(dir.path, 'Docs')).createSync();
    File(p.join(dir.path, 'Docs', 'd.pdf')).writeAsStringSync('pdf');
    // A plain folder stands in for the cloud, so no sign-in is needed.
    tool = RcloneTool(
      configFile: File(p.join(dir.path, '..', 'gd_missing_${dir.hashCode}.conf')),
      remoteRoot: '${dir.path}${Platform.pathSeparator}',
    );
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Future<bool> available() async => await tool.find() != null;

  test('lists top folders, top files and files inside a folder', () async {
    if (!await available()) return markTestSkipped('rclone is not installed');
    expect((await tool.topFolders())..sort(), ['Docs', 'Pictures']);
    final top = await tool.listFiles('');
    expect(top.map((f) => f.path), ['top.txt']);
    final pics = await tool.listFiles('Pictures');
    expect(pics.map((f) => f.path).toList()..sort(), ['Pictures/2020/a b.jpg', 'Pictures/c.png']);
    expect(pics.firstWhere((f) => f.name == 'c.png').size, 3);
    expect(pics.first.modified, isNotNull);
  });

  test('downloads one file to the place asked for', () async {
    if (!await available()) return markTestSkipped('rclone is not installed');
    final dest = File(p.join(dir.path, 'out', '0.jpg'));
    await tool.copyTo('Pictures/2020/a b.jpg', dest);
    expect(dest.readAsStringSync(), 'picture');
  });

  test('a missing file gives a readable error', () async {
    if (!await available()) return markTestSkipped('rclone is not installed');
    expect(
      () => tool.copyTo('nope.txt', File(p.join(dir.path, 'out', 'x'))),
      throwsA(isA<RcloneException>()),
    );
  });
}
