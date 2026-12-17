import 'drive_state.dart';

enum DateFilter { any, week, month, year }

enum SizeFilter { any, over10, over100, over1000 }

int sizeLimit(SizeFilter s) => switch (s) {
      SizeFilter.any => 0,
      SizeFilter.over10 => 10 * 1024 * 1024,
      SizeFilter.over100 => 100 * 1024 * 1024,
      SizeFilter.over1000 => 1024 * 1024 * 1024,
    };

/// What a search narrows the drive down to. All of it is worked out on this
/// device; nothing is sent to Telegram.
class SearchFilter {
  SearchFilter({
    this.kinds = const {},
    this.starredOnly = false,
    this.date = DateFilter.any,
    this.size = SizeFilter.any,
    this.album,
    this.oneCopyOnly = false,
  });

  /// 'photos', 'videos', 'docs', 'other'. Empty means any.
  Set<String> kinds;
  bool starredOnly;
  DateFilter date;
  SizeFilter size;
  String? album;

  /// Only files that are not in both accounts yet.
  bool oneCopyOnly;

  bool get active =>
      kinds.isNotEmpty ||
      starredOnly ||
      date != DateFilter.any ||
      size != SizeFilter.any ||
      album != null ||
      oneCopyOnly;

  int get count =>
      (kinds.isNotEmpty ? 1 : 0) +
      (starredOnly ? 1 : 0) +
      (date != DateFilter.any ? 1 : 0) +
      (size != SizeFilter.any ? 1 : 0) +
      (album != null ? 1 : 0) +
      (oneCopyOnly ? 1 : 0);

  void clear() {
    kinds = {};
    starredOnly = false;
    date = DateFilter.any;
    size = SizeFilter.any;
    album = null;
    oneCopyOnly = false;
  }
}

/// Every word typed must be found in the file's folder, name or albums. A
/// four-digit number also matches the year the picture was taken.
bool matchesText(DriveEntry e, String text) {
  final words = text.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  if (words.isEmpty) return true;
  final hay = '${e.folder}/${e.name} ${e.albums.join(' ')}'.toLowerCase();
  final year = DateTime.tryParse(e.shownAt)?.toLocal().year;
  for (final w in words) {
    if (hay.contains(w)) continue;
    if (RegExp(r'^\d{4}$').hasMatch(w) && year != null && '$year' == w) continue;
    return false;
  }
  return true;
}

bool matchesFilter(
  DriveEntry e,
  SearchFilter f, {
  required String Function(String name) kindOf,
  required DateTime now,
  required bool mirrorExpected,
}) {
  if (f.kinds.isNotEmpty && !f.kinds.contains(kindOf(e.name))) return false;
  if (f.starredOnly && !e.favorite) return false;
  if (f.size != SizeFilter.any && e.size < sizeLimit(f.size)) return false;
  if (f.album != null && !e.albums.contains(f.album)) return false;
  if (f.oneCopyOnly &&
      !(mirrorExpected &&
          (e.mirrorMsgIds.length < e.parts || e.mirrorMsgIds.take(e.parts).any((id) => id <= 0)))) {
    return false;
  }
  if (f.date != DateFilter.any) {
    final t = DateTime.tryParse(e.shownAt)?.toLocal();
    if (t == null) return false;
    final days = switch (f.date) {
      DateFilter.week => 7,
      DateFilter.month => 31,
      DateFilter.year => 366,
      DateFilter.any => 0,
    };
    if (now.difference(t) > Duration(days: days) || t.isAfter(now.add(const Duration(days: 1)))) {
      return false;
    }
  }
  return true;
}
