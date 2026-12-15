import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/delete_guard.dart';
import 'package:gramdrive/drive/drive_controller.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/telegram/account.dart';

DriveEntry file(String id) => DriveEntry(
      id: id, name: '$id.jpg', folder: '', size: 1000, sha256: id, parts: 1,
      uploadedAt: '2026-01-01T00:00:00Z', complete: true,
    );

void main() {
  group('how careful to be', () {
    test('a few files need only the usual question', () {
      expect(assessDelete(count: 3, total: 1000, permanent: true), DeleteLevel.normal);
      expect(assessDelete(count: 3, total: 1000, permanent: false), DeleteLevel.normal);
    });

    test('permanent deletes get firmer as they grow', () {
      expect(assessDelete(count: 5, total: 1000, permanent: true), DeleteLevel.serious);
      expect(assessDelete(count: 19, total: 1000, permanent: true), DeleteLevel.serious);
      expect(assessDelete(count: 20, total: 1000, permanent: true), DeleteLevel.typed);
      // Half of a small library is a lot, even if the number is small.
      expect(assessDelete(count: 5, total: 10, permanent: true), DeleteLevel.typed);
    });

    test('moving to the Trash can be undone, so it asks less', () {
      expect(assessDelete(count: 19, total: 1000, permanent: false), DeleteLevel.normal);
      expect(assessDelete(count: 20, total: 1000, permanent: false), DeleteLevel.serious);
      expect(assessDelete(count: 10, total: 20, permanent: false), DeleteLevel.serious);
      expect(assessDelete(count: 500, total: 500, permanent: false), DeleteLevel.serious);
    });

    test('nothing to delete is never alarming', () {
      expect(assessDelete(count: 0, total: 10, permanent: true), DeleteLevel.normal);
      expect(assessDelete(count: 5, total: 0, permanent: true), DeleteLevel.normal);
    });
  });

  group('the automatic clean-up', () {
    test('waits when it would remove half the library by itself', () {
      expect(holdAutoPurge(count: 600, total: 1000), isTrue);
      expect(holdAutoPurge(count: 10, total: 20), isTrue);
    });

    test('carries on for a normal amount', () {
      expect(holdAutoPurge(count: 30, total: 1000), isFalse);
      expect(holdAutoPurge(count: 9, total: 10), isFalse); // too few to matter
      expect(holdAutoPurge(count: 0, total: 0), isFalse);
    });
  });

  group('the controller enforces it, not just the screen', () {
    late DriveController d;
    setUp(() {
      d = DriveController(
        vault: AccountController(id: 'vault', label: 'Vault'),
        mirror: AccountController(id: 'mirror', label: 'Mirror'),
      );
      for (var i = 0; i < 30; i++) {
        d.state.entries.add(file('f$i'));
      }
    });

    test('a large permanent delete is refused until confirmed', () {
      final ids = [for (var i = 0; i < 25; i++) 'f$i'];
      expect(d.deleteLevel(ids, permanent: true), DeleteLevel.typed);
      expect(d.deleteEntries(ids), throwsA(isA<MassDeleteBlocked>()));
      expect(d.state.entries, hasLength(30)); // nothing was removed
    });

    test('emptying a big Trash is refused too', () {
      for (final e in d.state.entries) {
        e.trashedAt = '2026-01-01T00:00:00Z';
      }
      expect(d.emptyTrash(), throwsA(isA<MassDeleteBlocked>()));
      expect(d.state.entries, hasLength(30));
    });

    test('the size and count helpers add up', () {
      expect(d.completeCount, 30);
      expect(d.bytesOf(['f1', 'f2', 'nope']), 2000);
    });
  });
}
