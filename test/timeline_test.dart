import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/timeline.dart';

DriveEntry e(String id, String taken, {String? uploaded}) => DriveEntry(
      id: id,
      name: '$id.jpg',
      folder: '',
      size: 1,
      sha256: id,
      parts: 1,
      uploadedAt: uploaded ?? '2026-01-01T00:00:00',
      takenAt: taken,
      complete: true,
    );

void main() {
  test('groups by local day, newest first', () {
    final groups = groupByDay([
      e('a', '2026-03-01T10:00:00'),
      e('b', '2026-03-01T18:00:00'),
      e('c', '2026-03-05T09:00:00'),
      e('d', '2025-12-31T09:00:00'),
    ]);
    expect(groups.length, 3);
    expect(groups.first.day, DateTime(2026, 3, 5));
    expect(groups[1].items.map((x) => x.id), ['b', 'a']);
    expect(groups.last.day, DateTime(2025, 12, 31));
  });

  test('falls back to the upload time when the date is unknown', () {
    final x = DriveEntry(
      id: 'x', name: 'x.jpg', folder: '', size: 1, sha256: 'x', parts: 1,
      uploadedAt: '2026-02-02T08:00:00',
    );
    expect(dayOf(x), DateTime(2026, 2, 2));
  });

  test('labels are friendly', () {
    final now = DateTime(2026, 5, 10, 15);
    expect(dayLabel(DateTime(2026, 5, 10), now), 'Today');
    expect(dayLabel(DateTime(2026, 5, 9), now), 'Yesterday');
    expect(dayLabel(DateTime(2026, 5, 3), now), 'Sun, 3 May');
    expect(dayLabel(DateTime(2025, 5, 3), now), 'Sat, 3 May 2025');
  });

  test('one scroll mark per month', () {
    final groups = groupByDay([
      e('a', '2026-03-05T10:00:00'),
      e('b', '2026-03-01T10:00:00'),
      e('c', '2026-02-20T10:00:00'),
      e('d', '2025-12-31T10:00:00'),
    ]);
    final marks = monthMarks(groups);
    expect(marks.map((m) => m.label), ['March 2026', 'February 2026', 'December 2025']);
    expect(marks.map((m) => m.groupIndex), [0, 2, 3]);
  });

  test('album names combine made albums and those in use', () {
    final a = e('a', '2026-03-05T10:00:00')..albums = ['Trip', 'Family'];
    expect(albumNames([a], ['Empty', 'trip2']), ['Empty', 'Family', 'Trip', 'trip2']);
  });

  test('year and month folder', () {
    expect(yearMonthFolder(DateTime(2026, 3, 9)), '2026/03 March');
  });

  test('favourites and albums survive the index and merge by latest change', () {
    final x = e('a', '2026-03-05T10:00:00');
    x.favorite = true;
    x.albums = ['Trip'];
    final back = DriveEntry.fromJson(x.toJson());
    expect(back.favorite, isTrue);
    expect(back.albums, ['Trip']);
    expect(back.takenAt, x.takenAt);
  });
}
