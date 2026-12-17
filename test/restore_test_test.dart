import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/checkup.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/restore_test.dart';

DriveEntry file(String id, String at, {int size = 1000, bool enc = false, int parts = 1}) =>
    DriveEntry(
      id: id, name: '$id.jpg', folder: '', size: size, sha256: id, parts: parts,
      uploadedAt: at, complete: true, encrypted: enc,
    );

void main() {
  final many = [
    for (var i = 1; i <= 40; i++) file('f$i', '2026-01-${i.toString().padLeft(2, '0')}T00:00:00Z'),
  ];

  group('choosing the files', () {
    test('always includes the oldest and the newest', () {
      final s = pickSample(many, 5, random: Random(1));
      expect(s.map((e) => e.id), containsAll(['f1', 'f40']));
      expect(s, hasLength(5));
    });

    test('includes an encrypted file and a split file when there are some', () {
      final pool = [
        ...many,
        file('enc', '2026-02-01T00:00:00Z', enc: true),
        file('big', '2026-02-02T00:00:00Z', size: 5000000000, parts: 3),
      ];
      final s = pickSample(pool, 5, random: Random(3));
      expect(s.any((e) => e.encrypted), isTrue);
      expect(s.any((e) => e.parts > 1), isTrue);
    });

    test('leaves encrypted files out when asked (encryption locked)', () {
      final pool = [...many, file('enc', '2026-02-01T00:00:00Z', enc: true)];
      final s = pickSample(pool, 10, random: Random(2), includeEncrypted: false);
      expect(s.any((e) => e.encrypted), isFalse);
    });

    test('never repeats a file, and copes with a tiny drive', () {
      final s = pickSample(many.take(3).toList(), 10, random: Random(4));
      expect(s.map((e) => e.id).toSet(), hasLength(3));
      expect(pickSample([], 5, random: Random(1)), isEmpty);
      expect(pickSample(many, 0, random: Random(1)), isEmpty);
    });

    test('skips earlier versions and unfinished files', () {
      final old = file('old', '2025-01-01T00:00:00Z')..supersededAt = '2026-01-01T00:00:00Z';
      final partial = DriveEntry(
        id: 'p', name: 'p.jpg', folder: '', size: 1, sha256: 'p', parts: 1,
        uploadedAt: '2024-01-01T00:00:00Z',
      );
      final s = pickSample([old, partial, ...many], 5, random: Random(5));
      expect(s.map((e) => e.id), isNot(contains('old')));
      expect(s.map((e) => e.id), isNot(contains('p')));
      expect(s.map((e) => e.id), contains('f1')); // oldest of the real files
    });
  });

  group('the verdict', () {
    RestoreCheck check(RestoreResult r) =>
        RestoreCheck(entry: many.first, source: 'vault')..result = r;

    test('all good', () {
      final s = summarizeRestore([check(RestoreResult.ok), check(RestoreResult.okPartial)]);
      expect(s.clean, isTrue);
      expect(s.passed, 2);
      expect(s.headline, 'Every tested copy restored correctly');
    });

    test('one bad copy fails the whole test', () {
      final s = summarizeRestore([
        check(RestoreResult.ok),
        check(RestoreResult.mismatch),
        check(RestoreResult.missing),
        check(RestoreResult.error),
      ]);
      expect(s.clean, isFalse);
      expect(s.failed, 3);
      expect(s.headline, '3 copies could not be restored');
    });

    test('skipped files are neither a pass nor a failure', () {
      final s = summarizeRestore([check(RestoreResult.skipped)]);
      expect(s.passed + s.failed, 0);
      expect(s.skipped, 1);
      expect(s.clean, isFalse); // nothing was proven
      expect(s.headline, 'Nothing could be tested');
    });
  });

  group('the health check asks about it', () {
    final now = DateTime.utc(2026, 7, 1);
    CheckItem restoreItem({DateTime? when, bool clean = true}) => evaluateCheckup(CheckFacts(
          vault: const ChannelFacts(role: 'vault'),
          lastVerify: now,
          lastRestoreTest: when,
          lastRestoreClean: clean,
          now: now,
        )).firstWhere((i) => i.id == 'restore-test');

    test('never tested is a warning with a button', () {
      final i = restoreItem();
      expect(i.status, CheckStatus.warning);
      expect(i.fixId, 'restore-test');
    });

    test('a failed test is a problem; an old one is a warning; a recent one is fine', () {
      expect(restoreItem(when: now, clean: false).status, CheckStatus.problem);
      expect(restoreItem(when: now.subtract(const Duration(days: 120))).status, CheckStatus.warning);
      expect(restoreItem(when: now.subtract(const Duration(days: 3))).status, CheckStatus.ok);
    });
  });
}
