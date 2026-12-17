import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/phone_plan.dart';

final now = DateTime(2026, 6, 1);

BackedUpAsset rec({int size = 100, int mod = 5, DateTime? created}) => BackedUpAsset(
      entryId: 'e1',
      size: size,
      modifiedMs: mod,
      createdMs: (created ?? DateTime(2026, 1, 1)).millisecondsSinceEpoch,
      at: '2026-01-02',
    );

DriveEntry entry({
  int size = 100,
  bool complete = true,
  List<int>? vault,
  List<int>? mirror,
  String? trashed,
  int parts = 1,
}) =>
    DriveEntry(
      id: 'e1',
      name: 'a.jpg',
      folder: '',
      size: size,
      sha256: 'x',
      parts: parts,
      uploadedAt: '2026-01-02',
      vaultMsgIds: vault ?? [11],
      mirrorMsgIds: mirror ?? [22],
      complete: complete,
      trashedAt: trashed,
    );

FreeUpBlock check({
  BackedUpAsset? r,
  DriveEntry? e,
  int size = 100,
  int mod = 5,
  bool confirmed = true,
  bool mirror = true,
  Duration keep = const Duration(days: 30),
}) =>
    canFreeUp(
      record: r,
      entry: e,
      localSize: size,
      localModifiedMs: mod,
      confirmedByTelegram: confirmed,
      needMirror: mirror,
      keepRecent: keep,
      now: now,
    );

void main() {
  test('a fully stored, unchanged, old picture may go', () {
    expect(check(r: rec(), e: entry()), FreeUpBlock.ok);
  });

  test('never when it was not backed up', () {
    expect(check(r: null, e: null), FreeUpBlock.notBackedUp);
  });

  test('never when the picture changed after the backup', () {
    expect(check(r: rec(), e: entry(), size: 120), FreeUpBlock.changedSince);
    expect(check(r: rec(), e: entry(), mod: 9), FreeUpBlock.changedSince);
  });

  test('never when the drive no longer has it, or it is in the Trash', () {
    expect(check(r: rec(), e: null), FreeUpBlock.missingInDrive);
    expect(check(r: rec(), e: entry(trashed: '2026-05-01')), FreeUpBlock.inTrash);
  });

  test('never when a copy is missing in the vault or the mirror', () {
    expect(check(r: rec(), e: entry(complete: false)), FreeUpBlock.notFullyStored);
    expect(check(r: rec(), e: entry(vault: [])), FreeUpBlock.notFullyStored);
    expect(check(r: rec(), e: entry(mirror: [])), FreeUpBlock.notFullyStored);
    expect(check(r: rec(), e: entry(mirror: [0])), FreeUpBlock.notFullyStored);
    // Without a mirror account, the vault copy alone is enough.
    expect(check(r: rec(), e: entry(mirror: []), mirror: false), FreeUpBlock.ok);
  });

  test('never when it is recent, or Telegram did not confirm it', () {
    expect(check(r: rec(created: DateTime(2026, 5, 20)), e: entry()), FreeUpBlock.tooRecent);
    expect(check(r: rec(), e: entry(), confirmed: false), FreeUpBlock.notChecked);
    expect(check(r: rec(created: DateTime(2026, 5, 20)), e: entry(), keep: Duration.zero),
        FreeUpBlock.ok);
  });

  test('multi-part files need every part', () {
    expect(check(r: rec(), e: entry(parts: 2, vault: [1], mirror: [2, 3])),
        FreeUpBlock.notFullyStored);
    expect(check(r: rec(), e: entry(parts: 2, vault: [1, 2], mirror: [3, 4])), FreeUpBlock.ok);
  });

  test('folders and records', () {
    expect(phoneFolder('Camera', DateTime(2026, 3, 9), byMonth: true),
        'Phone backup/Camera/2026/03 March');
    expect(phoneFolder('WhatsApp/Images', DateTime(2026, 3, 9), byMonth: false),
        'Phone backup/WhatsApp_Images');
    expect(phoneFolder('', DateTime(2026, 3, 9), byMonth: false), 'Phone backup/Camera');
    final r = BackedUpAsset.fromJson(rec().toJson());
    expect(r.entryId, 'e1');
    expect(r.size, 100);
  });
}
