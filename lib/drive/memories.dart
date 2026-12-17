import 'drive_state.dart';
import 'timeline.dart';

/// Pictures and videos from around today's date in earlier years.
class Memory {
  Memory(this.yearsAgo, this.items);
  final int yearsAgo;
  final List<DriveEntry> items;

  String get title => yearsAgo == 1 ? '1 year ago' : '$yearsAgo years ago';
}

/// "On this day": for each earlier year, what was taken within [window] days
/// of today's date. Archived files are left out. Most recent year first.
List<Memory> memoriesFor(
  Iterable<DriveEntry> media,
  DateTime today, {
  int window = 1,
}) {
  final byYear = <int, List<DriveEntry>>{};
  for (final e in media) {
    if (e.archived) continue;
    final d = dayOf(e);
    if (d.year >= today.year || d.year < 1990) continue;
    // The same calendar day, this year (29 February falls on the 28th).
    final lastDay = DateTime(today.year, d.month + 1, 0).day;
    final here = DateTime(today.year, d.month, d.day > lastDay ? lastDay : d.day);
    final gap = DateTime(today.year, today.month, today.day).difference(here).inDays.abs();
    if (gap > window) continue;
    byYear.putIfAbsent(today.year - d.year, () => []).add(e);
  }
  final years = byYear.keys.toList()..sort();
  return [
    for (final y in years)
      Memory(
        y,
        byYear[y]!..sort((a, b) => b.shownAt.compareTo(a.shownAt)),
      ),
  ];
}
