import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_state.dart';
import 'package:gramdrive/drive/memories.dart';

DriveEntry e(String id, String taken, {bool archived = false}) => DriveEntry(
      id: id, name: '$id.jpg', folder: '', size: 1, sha256: id, parts: 1,
      uploadedAt: '2026-01-01T00:00:00', takenAt: taken, complete: true, archived: archived,
    );

void main() {
  final today = DateTime(2026, 6, 15, 10);

  test('finds the same day in earlier years, most recent first', () {
    final m = memoriesFor([
      e('a', '2024-06-15T12:00:00'),
      e('b', '2021-06-15T09:00:00'),
      e('c', '2024-06-15T18:00:00'),
      e('d', '2025-03-01T12:00:00'),
    ], today);
    expect(m.map((x) => x.yearsAgo), [2, 5]);
    expect(m.first.items.map((x) => x.id), ['c', 'a']);
    expect(m.first.title, '2 years ago');
  });

  test('a day either side counts, further does not', () {
    final m = memoriesFor([
      e('near', '2025-06-14T12:00:00'),
      e('near2', '2025-06-16T12:00:00'),
      e('far', '2025-06-20T12:00:00'),
    ], today);
    expect(m.single.items.map((x) => x.id).toSet(), {'near', 'near2'});
    expect(m.single.title, '1 year ago');
  });

  test('this year, archived and impossible dates are left out', () {
    final m = memoriesFor([
      e('now', '2026-06-15T12:00:00'),
      e('hidden', '2024-06-15T12:00:00', archived: true),
      e('old', '1970-06-15T12:00:00'),
    ], today);
    expect(m, isEmpty);
  });

  test('29 February is remembered on the 28th of other years', () {
    final m = memoriesFor([e('leap', '2024-02-29T12:00:00')], DateTime(2026, 2, 28));
    expect(m.single.items.single.id, 'leap');
  });
}
