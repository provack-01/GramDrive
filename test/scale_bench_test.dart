import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/index_codec.dart';

/// How the index behaves as the library grows. The size comes from the
/// GD_BENCH_N environment variable (default 5,000, so normal test runs stay
/// quick). Prints timings; it only fails if something is wildly slow.
DriveEntry fake(Random r, int i) {
  String hex(int n) => List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
  final month = 1 + i % 12;
  return DriveEntry(
    id: '${1700000000000000 + i * 37}',
    name: 'IMG_2023${month.toString().padLeft(2, '0')}15_${100000 + i}.jpg',
    folder: 'Phone backup/Camera/2023/${month.toString().padLeft(2, '0')} Month',
    size: 2000000 + r.nextInt(5000000),
    sha256: hex(64),
    parts: 1,
    uploadedAt: '2026-05-0${1 + i % 9}T10:11:12.123456Z',
    vaultMsgIds: [4000000000 + i * 3],
    mirrorMsgIds: [4000000001 + i * 3],
    complete: true,
    channel: 'photos',
    takenAt: '2023-${month.toString().padLeft(2, '0')}-15T09:10:11.000Z',
    aspect: 1.5,
  )..thumbRef = ['pack${i ~/ 150}', (i % 150) * 9000, 9000];
}

void main() {
  final n = int.tryParse(Platform.environment['GD_BENCH_N'] ?? '') ?? 5000;

  test('index cost at $n files', () async {
    final r = Random(7);
    final s = DriveState()..deviceId = 'bench';
    for (var i = 0; i < n; i++) {
      s.entries.add(fake(r, i));
    }
    final w = Stopwatch()..start();
    int lap() {
      final t = w.elapsedMilliseconds;
      w.reset();
      return t;
    }

    final json = jsonEncode(s.indexJson());
    final tJson = lap();
    final file = await encodeIndexFile(s, null);
    final tEncode = lap();
    // What the app writes to disk after every uploaded file today.
    final saved = jsonEncode({'entries': [for (final e in s.entries) e.toJson()]});
    final tSave = lap();
    final back = DriveState();
    final merge = mergeIndex(back, jsonDecode(json) as Map<String, dynamic>);
    final tMerge = lap();
    expect(merge.changedLocal, isTrue);
    expect(back.entries.length, n);

    // ignore: avoid_print
    print('''
=== $n files ===
index JSON:            ${(json.length / 1048576).toStringAsFixed(1)} MB   (${tJson} ms to build)
index file (gzip):     ${(file.length / 1048576).toStringAsFixed(1)} MB   (${tEncode} ms to build and compress)
local save (per file): ${(saved.length / 1048576).toStringAsFixed(1)} MB   (${tSave} ms to build text)
merge a pulled index:  $tMerge ms
''');
    expect(tEncode, lessThan(120000));
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('saving and updating at $n files', () async {
    final dir = Directory.systemTemp.createTempSync('gd_scale_');
    DriveState.overrideDir = dir;
    try {
      final r = Random(7);
      final s = DriveState()..deviceId = 'bench';
      for (var i = 0; i < n; i++) {
        s.entries.add(fake(r, i));
      }
      final w = Stopwatch()..start();
      int lap() {
        final t = w.elapsedMilliseconds;
        w.reset();
        return t;
      }

      await s.save();
      final tFirst = lap();
      // What happens after each uploaded file from now on.
      s.entries[n ~/ 2].favorite = true;
      s.entries.add(fake(r, n + 1));
      await s.save();
      final tNext = lap();
      var tTen = 0;
      for (var k = 0; k < 10; k++) {
        s.entries.add(fake(r, n + 10 + k));
        await s.save();
      }
      tTen = lap();
      final pending = s.pending.length;
      final update = await encodeIndexFile(s, null, onlyIds: s.pending.take(100).toSet());
      final tUpdate = lap();
      final back = await DriveState.load();
      final tLoad = lap();
      expect(back.entries.length, n + 11);

      // ignore: avoid_print
      print('''
=== $n files, new storage ===
first save (writes everything once): $tFirst ms
save after one uploaded file:        $tNext ms   (was about 2500 ms at 200,000)
ten more saves:                      ${tTen ~/ 10} ms each
update file for 100 changed files:   ${(update.length / 1024).toStringAsFixed(1)} KB  ($tUpdate ms)
start-up load:                       $tLoad ms
files waiting to be sent:            $pending
''');
      expect(tNext, lessThan(5000));
    } finally {
      DriveState.overrideDir = null;
      dir.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 8)));
}
