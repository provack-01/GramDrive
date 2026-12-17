import 'drive_state.dart';

/// Pictures and videos of one day.
class DayGroup {
  DayGroup(this.day, this.items);
  final DateTime day;
  final List<DriveEntry> items;
}

/// A point on the scroll bar: the first day of a month.
class MonthMark {
  const MonthMark(this.label, this.groupIndex, this.year, this.month);
  final String label;
  final int groupIndex;
  final int year;
  final int month;
}

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
  'September', 'October', 'November', 'December',
];
const _short = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov',
  'Dec',
];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// The local calendar day a file belongs to.
DateTime dayOf(DriveEntry e) {
  final t = DateTime.tryParse(e.shownAt) ?? DateTime.fromMillisecondsSinceEpoch(0);
  final local = t.toLocal();
  return DateTime(local.year, local.month, local.day);
}

DateTime _momentOf(DriveEntry e) =>
    DateTime.tryParse(e.shownAt)?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0);

/// Newest day first; inside a day, newest first.
List<DayGroup> groupByDay(Iterable<DriveEntry> entries) {
  final byDay = <DateTime, List<DriveEntry>>{};
  for (final e in entries) {
    byDay.putIfAbsent(dayOf(e), () => []).add(e);
  }
  final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final d in days)
      DayGroup(d, byDay[d]!..sort((a, b) => _momentOf(b).compareTo(_momentOf(a)))),
  ];
}

String dayLabel(DateTime day, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  final base = '${_weekdays[day.weekday - 1]}, ${day.day} ${_short[day.month - 1]}';
  return day.year == now.year ? base : '$base ${day.year}';
}

String monthLabel(int year, int month) => '${_months[month - 1]} $year';

/// One mark per month, pointing at the first group of that month.
List<MonthMark> monthMarks(List<DayGroup> groups) {
  final marks = <MonthMark>[];
  int? lastYear, lastMonth;
  for (var i = 0; i < groups.length; i++) {
    final d = groups[i].day;
    if (d.year != lastYear || d.month != lastMonth) {
      marks.add(MonthMark(monthLabel(d.year, d.month), i, d.year, d.month));
      lastYear = d.year;
      lastMonth = d.month;
    }
  }
  return marks;
}

/// Albums in use: those made on purpose plus any a file belongs to.
List<String> albumNames(Iterable<DriveEntry> entries, Iterable<String> made) {
  final names = <String>{...made};
  for (final e in entries) {
    names.addAll(e.albums);
  }
  return names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// Folders a picture may be filed under automatically: Year/Month.
String yearMonthFolder(DateTime t) =>
    '${t.year}/${t.month.toString().padLeft(2, '0')} ${_months[t.month - 1]}';
