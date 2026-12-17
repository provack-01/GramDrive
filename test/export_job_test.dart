import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_controller.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/export/export_job.dart';
import 'package:gramdrive/telegram/account.dart';
import 'package:path/path.dart' as p;

DriveEntry entry(String id, String name,
        {String folder = '', bool encrypted = false, String taken = '2024-05-06T10:00:00Z'}) =>
    DriveEntry(
      id: id, name: name, folder: folder, size: 4, sha256: 'sha$id', parts: 1,
      uploadedAt: '2026-01-01T00:00:00Z', takenAt: taken, complete: true, encrypted: encrypted,
    );

void main() {
  late Directory dest;
  late DriveController d;
  var calls = <String>[];

  setUp(() {
    dest = Directory.systemTemp.createTempSync('gd_export_');
    d = DriveController(
      vault: AccountController(id: 'vault', label: 'Vault'),
      mirror: AccountController(id: 'mirror', label: 'Mirror'),
    );
    d.state.entries.addAll([
      entry('1', 'a.jpg', folder: '2024/05 May'),
      entry('2', 'b.txt'),
      entry('3', 'secret.pdf', folder: 'Private', encrypted: true),
    ]);
    calls = [];
  });

  tearDown(() => dest.deleteSync(recursive: true));

  ExportJob job({Future<void> Function(DriveEntry, File)? saver}) => ExportJob(d,
      saver: saver ??
          (e, f) async {
            calls.add(e.id);
            await f.writeAsString('DATA');
          });

  test('saves files in their folders, with dates and list files', () async {
    final j = job();
    j.prepare();
    await j.chooseDestination(dest.path);
    await j.start();
    // The encrypted file is skipped while encryption is locked.
    expect(j.stage, ExportStage.finished);
    expect(j.saved, 2);
    expect(j.lockedSkipped, 1);
    final a = File(p.join(dest.path, '2024', '05 May', 'a.jpg'));
    expect(a.readAsStringSync(), 'DATA');
    expect(a.lastModifiedSync().toUtc().year, 2024);
    expect(File(p.join(dest.path, 'b.txt')).existsSync(), isTrue);
    expect(File(p.join(dest.path, 'Private', 'secret.pdf')).existsSync(), isFalse);
    final sums = File(p.join(dest.path, 'SHA256SUMS.txt')).readAsStringSync();
    expect(sums, contains('sha1 *2024/05 May/a.jpg'));
    expect(sums, isNot(contains('secret.pdf')));
    expect(File(p.join(dest.path, 'manifest.csv')).readAsStringSync(), contains('b.txt'));
    expect(File(p.join(dest.path, 'README.txt')).existsSync(), isTrue);
    // No half-written files are left behind.
    expect(dest.listSync(recursive: true).any((f) => f.path.endsWith('.gdpart')), isFalse);
  });

  test('running again only adds what is new', () async {
    var j = job();
    j.prepare();
    await j.chooseDestination(dest.path);
    await j.start();
    expect(calls.length, 2);
    d.state.entries.add(entry('4', 'new.jpg'));
    calls.clear();
    j = job();
    j.prepare();
    await j.chooseDestination(dest.path);
    await j.start();
    expect(calls, ['4']);
    expect(j.alreadyThere, 2);
  });

  test('one failure does not stop the rest, and is listed', () async {
    final j = job(saver: (e, f) async {
      if (e.id == '2') throw const FileSystemException('boom');
      await f.writeAsString('DATA');
    });
    j.prepare();
    await j.chooseDestination(dest.path);
    await j.start();
    expect(j.failures.single, contains('b.txt'));
    expect(j.saved, 1);
    expect(j.stage, ExportStage.finished);
    expect(File(p.join(dest.path, 'SHA256SUMS.txt')).readAsStringSync(), isNot(contains('b.txt')));
  });

  test('a full disk pauses instead of failing every file', () async {
    final j = job(saver: (e, f) async {
      throw FileSystemException('write', f.path, const OSError('disk full', 112));
    });
    j.prepare();
    await j.chooseDestination(dest.path);
    await j.start();
    expect(j.stage, ExportStage.paused);
    expect(j.message, contains('disk is full'));
    expect(j.failures, isEmpty);
  });

  test('one folder only', () async {
    final j = job();
    j.prepare(folder: '2024');
    await j.chooseDestination(dest.path);
    await j.start();
    expect(calls, ['1']);
  });
}
