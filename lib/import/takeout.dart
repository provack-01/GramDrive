import 'dart:convert';

import '../drive/timeline.dart';

/// One file inside an export (a folder or a ZIP): its path with "/" between
/// folders, its size, and when it was last changed (if known).
class ExportFile {
  const ExportFile(this.path, this.size, {this.modified});
  final String path;
  final int size;
  final DateTime? modified;

  String get name => path.split('/').last;
  String get dir => path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '';
}

/// What Google keeps about a photo in its small JSON file.
class SidecarInfo {
  const SidecarInfo({this.takenAt, this.favorite = false, this.archived = false});
  final DateTime? takenAt;
  final bool favorite;
  final bool archived;
}

/// Reads the date taken, the star and the archived flag from a Google
/// Photos JSON file.
SidecarInfo? parseSidecar(String text) {
  try {
    final j = jsonDecode(text);
    if (j is! Map) return null;
    DateTime? at;
    for (final key in const ['photoTakenTime', 'creationTime']) {
      final t = j[key];
      if (t is Map) {
        final s = int.tryParse('${t['timestamp']}');
        // 0 means "unknown" in these files.
        if (s != null && s > 86400) {
          at = DateTime.fromMillisecondsSinceEpoch(s * 1000, isUtc: true);
          break;
        }
      }
    }
    return SidecarInfo(
      takenAt: at,
      favorite: j['favorited'] == true,
      archived: j['archived'] == true,
    );
  } catch (_) {
    return null;
  }
}

const _metaNames = {
  'metadata.json',
  'print-subscriptions.json',
  'shared_album_comments.json',
  'user-generated-memory-titles.json',
};

bool isSidecarName(String name) =>
    name.toLowerCase().endsWith('.json') && !_metaNames.contains(name.toLowerCase());

bool isIgnoredName(String name) {
  final n = name.toLowerCase();
  return n.endsWith('.json') ||
      n.endsWith('.html') ||
      n.endsWith('.csv') ||
      n == 'desktop.ini' ||
      n == 'thumbs.db' ||
      n.startsWith('.') ||
      n.startsWith('~\$') ||
      n.endsWith('.tmp');
}

const _supp = 'supplemental-metadata';

final _dupAtEnd = RegExp(r'\((\d+)\)$');
final _dupInName = RegExp(r'^(.*)\((\d+)\)(\.[^.]*)?$');
final _edited = RegExp(r'-(edited|edite|edit|edi)(?=\.[^.]*$|$)');

/// The first 46 characters: Google cuts longer names to that length.
const _cut = 46;

/// Finds the JSON file that belongs to a picture, among the JSON files of
/// the same folder.
///
/// Google names them in several ways: `IMG.jpg.json`, the newer
/// `IMG.jpg.supplemental-metadata.json`, shortened versions of both for long
/// names, `IMG(1).jpg` going with `IMG.jpg(1).json`, and edited copies
/// (`IMG-edited.jpg`) sharing the original's file.
class SidecarIndex {
  SidecarIndex(Iterable<String> jsonNames) {
    for (final json in jsonNames) {
      if (!json.toLowerCase().endsWith('.json')) continue;
      var b = json.substring(0, json.length - 5);
      String dup = '';
      final m = _dupAtEnd.firstMatch(b);
      if (m != null) {
        dup = m.group(1)!;
        b = b.substring(0, m.start);
      }
      final bases = <String>{b};
      // "...jpg.supplemental-metadata", possibly cut short anywhere.
      for (var k = 0; k < b.length; k++) {
        if (b[k] != '.') continue;
        final tail = b.substring(k + 1);
        if (tail.isNotEmpty && _supp.startsWith(tail)) bases.add(b.substring(0, k));
      }
      for (final base in bases) {
        _byKey.putIfAbsent('$dup|$base', () => json);
      }
    }
  }

  final _byKey = <String, String>{};

  String? find(String mediaName) {
    var base = mediaName;
    var dup = '';
    final m = _dupInName.firstMatch(mediaName);
    if (m != null) {
      dup = m.group(2)!;
      base = '${m.group(1)}${m.group(3) ?? ''}';
    }
    final tries = <String>[base];
    final unedited = base.replaceFirst(_edited, '');
    if (unedited != base) tries.add(unedited);
    for (final t in tries) {
      final hit = _byKey['$dup|$t'];
      if (hit != null) return hit;
      if (t.length > _cut) {
        final cut = _byKey['$dup|${t.substring(0, _cut)}'];
        if (cut != null) return cut;
      }
    }
    return null;
  }
}

// ---- Folders --------------------------------------------------------------

/// "Photos from 2021" is Google's own year folder; any other folder is an
/// album the owner made.
bool isYearFolder(String name) => RegExp(
      r"^(photos from|fotos von|photos de|fotos de|fotos del|foto's van|foto del|foto dal|zdjęcia z|фото за)\s+(19|20)\d\d$",
      caseSensitive: false,
    ).hasMatch(name.trim());

/// Cuts the export's own wrapper off a path: `Takeout/Google Photos/...`.
List<String> insideProduct(List<String> segments) {
  for (var i = 0; i < segments.length - 1; i++) {
    final s = segments[i].toLowerCase();
    if (s.contains('google') && (s.contains('photo') || s.contains('foto') || s.contains('zdj'))) {
      return segments.sublist(i + 1);
    }
  }
  if (segments.isNotEmpty && segments.first == 'Takeout' && segments.length > 2) {
    return segments.sublist(2);
  }
  return segments;
}

// ---- The plan -------------------------------------------------------------

class PlannedFile {
  PlannedFile({
    required this.source,
    required this.name,
    required this.folder,
    required this.size,
    this.takenAt,
    this.favorite = false,
    this.archived = false,
    List<String>? albums,
    this.guessedDate = false,
  }) : albums = albums ?? [];

  /// True when the date is only the file's own change date, so a picture's
  /// real date (from its EXIF data) is looked for when it is imported.
  final bool guessedDate;

  /// The path inside the export.
  final String source;
  final String name;

  /// Where it goes in the drive.
  final String folder;
  final int size;
  final DateTime? takenAt;
  final bool favorite;
  final bool archived;
  final List<String> albums;
}

class ImportPlan {
  final files = <PlannedFile>[];
  var duplicates = 0;
  var withoutDate = 0;
  var favorites = 0;
  final albums = <String>{};
  int get bytes => files.fold(0, (a, f) => a + f.size);
}

/// Decides what goes where. [infos] has the JSON content for each picture's
/// sidecar (by the picture's own path). The same picture often sits in the
/// year folder and in one or more albums: it is stored once and listed in
/// each album.
ImportPlan planTakeout(
  List<ExportFile> files,
  Map<String, SidecarInfo> infos, {
  String root = 'Google Photos',
  bool byMonth = true,
}) {
  final plan = ImportPlan();
  final groups = <String, List<(ExportFile, List<String>)>>{};
  for (final f in files) {
    if (isIgnoredName(f.name)) continue;
    final inside = insideProduct(f.path.split('/'));
    final folderSegs = inside.sublist(0, inside.length - 1);
    final info = infos[f.path];
    final at = info?.takenAt;
    final taken = at == null ? null : at.millisecondsSinceEpoch ~/ 1000;
    final key = '${f.name}|${f.size}|${taken ?? ''}';
    (groups[key] ??= []).add((f, folderSegs));
  }
  for (final entry in groups.entries) {
    final members = entry.value;
    // Prefer the copy in a year folder: it is the plain original.
    members.sort((a, b) {
      final ay = a.$2.isNotEmpty && isYearFolder(a.$2.last) ? 0 : 1;
      final by = b.$2.isNotEmpty && isYearFolder(b.$2.last) ? 0 : 1;
      return ay != by ? ay - by : a.$1.path.compareTo(b.$1.path);
    });
    final primary = members.first.$1;
    final info = infos[primary.path] ??
        members.map((m) => infos[m.$1.path]).firstWhere((i) => i != null, orElse: () => null);
    final albums = <String>{
      for (final m in members)
        if (m.$2.isNotEmpty && !isYearFolder(m.$2.last)) m.$2.join(' / '),
    }.toList()
      ..sort();
    final taken = info?.takenAt ?? primary.modified;
    if (info?.takenAt == null) plan.withoutDate++;
    final local = taken?.toLocal();
    final folder = local == null
        ? '$root/Undated'
        : byMonth
            ? '$root/${yearMonthFolder(local)}'
            : '$root/${local.year}';
    final fav = members.any((m) => infos[m.$1.path]?.favorite == true);
    final arch = members.any((m) => infos[m.$1.path]?.archived == true);
    plan.duplicates += members.length - 1;
    if (fav) plan.favorites++;
    plan.albums.addAll(albums);
    plan.files.add(PlannedFile(
      source: primary.path,
      name: primary.name,
      folder: folder,
      size: primary.size,
      takenAt: taken,
      favorite: fav,
      archived: arch,
      albums: albums,
      guessedDate: info?.takenAt == null,
    ));
  }
  plan.files.sort((a, b) => a.source.compareTo(b.source));
  return plan;
}

/// A plain folder (OneDrive, an old disk, anything): the folders are kept as
/// they are, under [root]. The date is the file's own change date.
ImportPlan planFolder(List<ExportFile> files, {required String root}) {
  final plan = ImportPlan();
  for (final f in files) {
    final n = f.name.toLowerCase();
    if (n.startsWith('.') ||
        n.startsWith('~\$') ||
        n == 'desktop.ini' ||
        n == 'thumbs.db' ||
        n.endsWith('.tmp')) {
      continue;
    }
    final dir = f.dir;
    plan.files.add(PlannedFile(
      source: f.path,
      name: f.name,
      folder: dir.isEmpty ? root : '$root/$dir',
      size: f.size,
      takenAt: f.modified,
      guessedDate: true,
    ));
  }
  return plan;
}

/// True if the files look like a Google Photos export: pictures with JSON
/// files beside them.
bool looksLikeTakeout(List<ExportFile> files) {
  var json = 0, media = 0;
  for (final f in files) {
    final n = f.name.toLowerCase();
    if (n.endsWith('.json') && !_metaNames.contains(n)) {
      json++;
    } else if (!isIgnoredName(f.name)) {
      media++;
    }
    if (json >= 3 && media >= 3) return true;
  }
  return false;
}
