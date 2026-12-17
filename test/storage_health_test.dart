import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/health_check.dart';
import 'package:gramdrive/drive/storage_overview.dart';

String kind(String n) => n.endsWith('.jpg') ? 'photos' : n.endsWith('.mp4') ? 'videos' : 'docs';

DriveEntry e(
  String id,
  String name,
  int size, {
  String taken = '2024-06-01T12:00:00Z',
  bool complete = true,
  String? trashed,
  String? sup,
  bool encrypted = false,
  List<int> mirror = const [9],
  String sha = '',
}) =>
    DriveEntry(
      id: id, name: name, folder: '', size: size, sha256: sha.isEmpty ? 'h$id' : sha, parts: 1,
      uploadedAt: '2026-01-01T00:00:00Z', takenAt: taken, complete: complete, trashedAt: trashed,
      supersededAt: sup, encrypted: encrypted, vaultMsgIds: [1], mirrorMsgIds: mirror.toList(),
    );

void main() {
  group('storage overview', () {
    final all = [
      e('1', 'a.jpg', 100, taken: '2024-06-01T12:00:00Z'),
      e('2', 'b.jpg', 300, taken: '2023-06-01T12:00:00Z', encrypted: true),
      e('3', 'c.mp4', 5000, taken: '2024-02-01T12:00:00Z', mirror: const []),
      e('4', 'd.pdf', 40, taken: '2024-03-01T12:00:00Z'),
      e('5', 'gone.jpg', 70, trashed: '2026-02-01'),
      e('6', 'old.jpg', 80, sup: '2026-02-01'),
      e('7', 'half.jpg', 90, complete: false),
      e('8', 'dup.jpg', 100, sha: 'h1'),
    ];
    final o = buildOverview(all, kindOf: kind, mirrorExpected: true, top: 2);

    test('counts only what is live in the totals', () {
      expect(o.files, 5);
      expect(o.bytes, 100 + 300 + 5000 + 40 + 100);
      expect(o.trashFiles, 1);
      expect(o.trashBytes, 70);
      expect(o.versionFiles, 1);
      expect(o.versionBytes, 80);
      expect(o.unfinished, 1);
    });

    test('splits by kind and by year, newest year first', () {
      expect(o.byKind['photos']!.files, 3);
      expect(o.byKind['videos']!.bytes, 5000);
      expect(o.byKind['docs']!.files, 1);
      expect(o.byYear.map((y) => y.year), [2024, 2023]);
      expect(o.byYear.first.files, 4);
    });

    test('lists the biggest files first', () {
      expect(o.largest.map((x) => x.id), ['3', '2']);
    });

    test('says what is not safe in both accounts', () {
      expect(o.notInMirror, 1);
      expect(o.notInMirrorBytes, 5000);
      expect(o.safeInBoth, 4);
      // With no mirror account, nothing counts as unprotected.
      expect(buildOverview(all, kindOf: kind, mirrorExpected: false).notInMirror, 0);
    });

    test('finds protection and tidy-up numbers', () {
      expect(o.encryptedFiles, 1);
      expect(o.plainFiles, 4);
      expect(o.duplicateFiles, 1);
      expect(o.duplicateBytes, 100);
    });

    test('an empty drive is fine', () {
      final empty = buildOverview(const [], kindOf: kind, mirrorExpected: true);
      expect(empty.files, 0);
      expect(empty.largest, isEmpty);
    });
  });

  group('automatic health check', () {
    final now = DateTime(2026, 6, 15);

    test('is due on the schedule', () {
      expect(isCheckDue(last: null, now: now, every: CheckEvery.monthly), isTrue);
      expect(isCheckDue(last: now.subtract(const Duration(days: 10)), now: now, every: CheckEvery.monthly), isFalse);
      expect(isCheckDue(last: now.subtract(const Duration(days: 30)), now: now, every: CheckEvery.monthly), isTrue);
      expect(isCheckDue(last: now.subtract(const Duration(days: 8)), now: now, every: CheckEvery.weekly), isTrue);
      expect(isCheckDue(last: null, now: now, every: CheckEvery.off), isFalse);
    });

    test('monthly is the default and bad values are safe', () {
      expect(checkEveryOf(null), CheckEvery.monthly);
      expect(checkEveryOf('weekly'), CheckEvery.weekly);
      expect(checkEveryOf('nonsense'), CheckEvery.monthly);
    });

    test('reports good and bad news in plain words', () {
      final ok = HealthReport(at: now, attention: 0, backupsClean: true, partsChecked: 10,
          restorePassed: 3, restoreFailed: 0, files: 120);
      expect(ok.healthy, isTrue);
      expect(ok.headline, 'Your drive is healthy');
      expect(ok.detail, contains('120 files'));
      final bad = HealthReport(at: now, attention: 2, backupsClean: false, partsChecked: 10,
          restorePassed: 2, restoreFailed: 1, files: 120);
      expect(bad.healthy, isFalse);
      expect(bad.headline, 'Your drive needs attention');
      expect(bad.detail, allOf(contains('2 things'), contains('missing'), contains('1 test restore failed')));
    });
  });
}
