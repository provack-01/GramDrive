import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/index_plan.dart';

PublishKind choose({
  bool needFull = false,
  bool pinned = true,
  bool mirrorMissing = false,
  int updates = 3,
  int snap = 1000000,
  int upd = 50000,
  int pending = 10,
  int total = 5000,
  bool deletions = false,
  bool meta = false,
}) =>
    choosePublish(
      needFull: needFull,
      pinnedExists: pinned,
      mirrorMissing: mirrorMissing,
      updatesInChannel: updates,
      snapshotBytes: snap,
      updateBytes: upd,
      pendingFiles: pending,
      totalFiles: total,
      newDeletions: deletions,
      metaDirty: meta,
    );

void main() {
  group('the caption', () {
    test('lists the updates and reads them back', () {
      final c = indexCaption([11, 22, 33]);
      expect(isIndexCaption(c), isTrue);
      expect(parseIndexCaption(c), [11, 22, 33]);
      expect(parseIndexCaption(indexCaption([])), isEmpty);
    });

    test('old and damaged captions list nothing', () {
      expect(isIndexCaption('gdindex2'), isTrue);
      expect(parseIndexCaption('gdindex2'), isEmpty);
      expect(parseIndexCaption('gdindex3 {oops'), isEmpty);
      expect(parseIndexCaption('hello'), isEmpty);
      expect(isIndexCaption('hello'), isFalse);
    });

    test('forty updates fit comfortably in a caption', () {
      final ids = [for (var i = 0; i < maxUpdates; i++) 4000000000 + i * 977];
      expect(indexCaption(ids).length, lessThan(1024));
    });
  });

  group('what to publish', () {
    test('only what changed, normally', () {
      expect(choose(), PublishKind.update);
    });

    test('nothing at all when nothing changed', () {
      expect(choose(pending: 0), PublishKind.nothing);
      expect(choose(pending: 0, deletions: true), PublishKind.update);
      expect(choose(pending: 0, meta: true), PublishKind.update);
    });

    test('a full index when it is the first, or the situation demands it', () {
      expect(choose(needFull: true, pending: 0), PublishKind.full);
      expect(choose(pinned: false), PublishKind.full);
      expect(choose(mirrorMissing: true), PublishKind.full);
    });

    test('updates are folded in once they pile up', () {
      expect(choose(updates: maxUpdates - 1), PublishKind.update);
      expect(choose(updates: maxUpdates), PublishKind.full);
      // Small index: more than 2 MB of updates.
      expect(choose(snap: 100000, upd: 3 * 1024 * 1024), PublishKind.full);
      // Big index: a third of it.
      expect(choose(snap: 30 * 1024 * 1024, upd: 5 * 1024 * 1024), PublishKind.update);
      expect(choose(snap: 30 * 1024 * 1024, upd: 11 * 1024 * 1024), PublishKind.full);
    });

    test('a huge change is sent as a full index', () {
      expect(choose(pending: 2000, total: 4000), PublishKind.full);
      expect(choose(pending: 2000, total: 200000), PublishKind.update);
      expect(choose(pending: 300, total: 400), PublishKind.update);
    });
  });
}
