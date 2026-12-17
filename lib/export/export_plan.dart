import '../drive/drive_state.dart';

const _reserved = {
  'con', 'prn', 'aux', 'nul',
  'com1', 'com2', 'com3', 'com4', 'com5', 'com6', 'com7', 'com8', 'com9',
  'lpt1', 'lpt2', 'lpt3', 'lpt4', 'lpt5', 'lpt6', 'lpt7', 'lpt8', 'lpt9',
};

/// Makes one file or folder name safe on every system: no characters
/// Windows refuses, no reserved names, no trailing dot or space, and not
/// too long (the ending, such as ".jpg", is kept).
String safeSegment(String name, {int max = 100}) {
  var s = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').trim();
  s = s.replaceAll(RegExp(r'[. ]+$'), '');
  if (s.isEmpty) s = '_';
  final dot = s.lastIndexOf('.');
  final stem = dot > 0 ? s.substring(0, dot) : s;
  if (_reserved.contains(stem.toLowerCase())) s = '_$s';
  if (s.length > max) {
    final ext = dot > 0 && s.length - dot <= 12 ? s.substring(dot) : '';
    s = s.substring(0, max - ext.length).replaceAll(RegExp(r'[. ]+$'), '') + ext;
  }
  return s;
}

class ExportItem {
  ExportItem(this.entry, this.relPath);
  final DriveEntry entry;

  /// Where it goes inside the export, with "/" between folders.
  final String relPath;
}

/// Decides where every file goes in the offline copy. Names are made safe,
/// and two files that would land on one name (even in a different case,
/// which Windows treats as the same) get "(2)", "(3)" and so on.
/// [folder] limits the export to one folder and everything inside it.
List<ExportItem> planExport(Iterable<DriveEntry> entries, {String folder = ''}) {
  final root = folder.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).join('/');
  final wanted = [
    for (final e in entries)
      if (e.complete && e.trashedAt == null && e.supersededAt == null)
        if (root.isEmpty || e.folder == root || e.folder.startsWith('$root/')) e,
  ]..sort((a, b) {
      final f = a.folder.compareTo(b.folder);
      return f != 0 ? f : (a.name.compareTo(b.name) != 0 ? a.name.compareTo(b.name) : a.id.compareTo(b.id));
    });
  final used = <String>{};
  final out = <ExportItem>[];
  for (final e in wanted) {
    final dirs = [
      for (final seg in e.folder.replaceAll('\\', '/').split('/'))
        if (seg.isNotEmpty) safeSegment(seg),
    ];
    final name = safeSegment(e.name);
    final dir = dirs.join('/');
    var candidate = dir.isEmpty ? name : '$dir/$name';
    var n = 1;
    while (!used.add(candidate.toLowerCase())) {
      n++;
      final dot = name.lastIndexOf('.');
      final numbered = dot > 0
          ? '${name.substring(0, dot)} ($n)${name.substring(dot)}'
          : '$name ($n)';
      candidate = dir.isEmpty ? numbered : '$dir/$numbered';
    }
    out.add(ExportItem(e, candidate));
  }
  return out;
}

String _csv(String v) =>
    v.contains(RegExp(r'[",\r\n]')) ? '"${v.replaceAll('"', '""')}"' : v;

/// A spreadsheet-friendly list of everything saved.
String manifestCsv(List<ExportItem> items) {
  final b = StringBuffer('path,size,sha256,date,starred,albums,encrypted_in_drive\r\n');
  for (final i in items) {
    final e = i.entry;
    b.write([
      _csv(i.relPath),
      '${e.size}',
      e.sha256,
      _csv(e.shownAt),
      e.favorite ? 'yes' : 'no',
      _csv(e.albums.join('; ')),
      e.encrypted ? 'yes' : 'no',
    ].join(','));
    b.write('\r\n');
  }
  return b.toString();
}

/// In the format of the standard `sha256sum` tool, so the copy can be
/// checked without GramDrive.
String sha256Sums(List<ExportItem> items) =>
    [for (final i in items) '${i.entry.sha256} *${i.relPath}'].join('\n') + (items.isEmpty ? '' : '\n');
