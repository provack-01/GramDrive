import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'drive_state.dart';

const _prime = 0x100000001b3;

int _mix(int h, int v) => ((h ^ v) * _prime) & 0x7fffffffffffffff;

int _mixList(int h, List<Object?>? list) {
  if (list == null) return _mix(h, 7);
  h = _mix(h, list.length);
  for (final v in list) {
    h = _mix(h, v.hashCode);
  }
  return h;
}

/// A number that changes whenever anything about a file that is saved
/// changes (63 bits, so a change is never missed by chance). Cheap enough to
/// work out for every file on every save.
int entryFingerprint(DriveEntry e) {
  var h = 0xcbf29ce484222325 & 0x7fffffffffffffff;
  h = _mix(h, e.name.hashCode);
  h = _mix(h, e.folder.hashCode);
  h = _mix(h, e.complete ? 1 : 2);
  h = _mix(h, e.trashedAt.hashCode);
  h = _mix(h, e.supersededAt.hashCode);
  h = _mix(h, e.modifiedAt.hashCode);
  h = _mix(h, e.favorite ? 1 : 2);
  h = _mix(h, e.archived ? 3 : 4);
  h = _mix(h, e.takenAt.hashCode);
  h = _mix(h, e.lineage.hashCode);
  h = _mix(h, e.aspect.hashCode);
  h = _mix(h, e.inFlightVault.hashCode);
  h = _mix(h, e.inFlightMirror.hashCode);
  h = _mixList(h, e.thumbRef);
  h = _mixList(h, e.vaultMsgIds);
  h = _mixList(h, e.mirrorMsgIds);
  h = _mixList(h, e.albums);
  return h;
}

/// The files of the drive on disk: one snapshot, plus a journal of what
/// changed since. Saving after each uploaded file appends a few lines instead
/// of rewriting everything, so it stays fast with hundreds of thousands of
/// files. The journal is folded into a new snapshot now and then.
///
/// Both files start with a generation number. A journal from an older
/// generation (left behind by a crash during that fold) is ignored, so it can
/// never put an old version of a file back.
class EntryStore {
  EntryStore(this.dir);
  final Directory dir;

  File get _snapshot => File(p.join(dir.path, 'entries.jsonl'));
  File get _journal => File(p.join(dir.path, 'entries.journal'));

  int generation = 0;
  int journalLines = 0;
  int journalBytes = 0;
  bool get hasSnapshot => _snapshot.existsSync();

  Stream<String> _lines(File f) =>
      f.openRead().transform(utf8.decoder).transform(const LineSplitter());

  /// Everything saved, with changes from the journal applied. A damaged line
  /// (for example one cut short by a crash) is skipped.
  Future<List<DriveEntry>> load() async {
    final map = <String, DriveEntry>{};
    generation = 0;
    journalLines = 0;
    journalBytes = 0;
    if (await _snapshot.exists()) {
      var first = true;
      await for (final line in _lines(_snapshot)) {
        if (line.isEmpty) continue;
        try {
          final j = jsonDecode(line) as Map<String, dynamic>;
          if (first && j.containsKey('gen')) {
            generation = (j['gen'] as num).toInt();
            first = false;
            continue;
          }
          first = false;
          final e = DriveEntry.fromJson(j);
          map[e.id] = e;
        } catch (_) {}
      }
    }
    if (await _journal.exists()) {
      var first = true;
      var useIt = false;
      await for (final line in _lines(_journal)) {
        if (line.isEmpty) continue;
        try {
          final j = jsonDecode(line) as Map<String, dynamic>;
          if (first) {
            first = false;
            useIt = j['gen'] == generation;
            if (!useIt) break;
            continue;
          }
          journalLines++;
          if (j.containsKey('del')) {
            map.remove(j['del']);
          } else {
            final e = DriveEntry.fromJson(j);
            map[e.id] = e;
          }
        } catch (_) {}
      }
      if (useIt) {
        journalBytes = await _journal.length();
      } else {
        // Left over from before the last fold: nothing in it is newer.
        try {
          await _journal.delete();
        } catch (_) {}
        journalLines = 0;
      }
    }
    return map.values.toList();
  }

  /// Adds the changes to the journal.
  Future<void> append(List<DriveEntry> changed, List<String> removed) async {
    if (changed.isEmpty && removed.isEmpty) return;
    await dir.create(recursive: true);
    final b = StringBuffer();
    if (!await _journal.exists()) b.writeln(jsonEncode({'gen': generation}));
    for (final e in changed) {
      b.writeln(jsonEncode(e.toJson()));
    }
    for (final id in removed) {
      b.writeln(jsonEncode({'del': id}));
    }
    final text = b.toString();
    final raf = await _journal.open(mode: FileMode.append);
    try {
      await raf.writeString(text);
      await raf.flush();
    } finally {
      await raf.close();
    }
    journalLines += changed.length + removed.length;
    journalBytes += text.length;
  }

  /// Time to fold the journal into a fresh snapshot?
  bool needsFold(int total) =>
      journalLines > 2000 && journalLines > total ~/ 4 || journalBytes > 40 * 1024 * 1024;

  /// Writes every file into a new snapshot and drops the journal.
  Future<void> fold(Iterable<DriveEntry> all) async {
    await dir.create(recursive: true);
    final next = generation + 1;
    final tmp = File('${_snapshot.path}.tmp');
    final sink = tmp.openWrite();
    sink.writeln(jsonEncode({'gen': next}));
    // Written in big pieces: far faster than one line at a time.
    final chunk = StringBuffer();
    var inChunk = 0;
    for (final e in all) {
      chunk.writeln(jsonEncode(e.toJson()));
      if (++inChunk >= 2000) {
        sink.write(chunk.toString());
        chunk.clear();
        inChunk = 0;
        await sink.flush();
      }
    }
    sink.write(chunk.toString());
    await sink.flush();
    await sink.close();
    await tmp.rename(_snapshot.path);
    generation = next;
    try {
      if (await _journal.exists()) await _journal.delete();
    } catch (_) {}
    journalLines = 0;
    journalBytes = 0;
  }

  Future<void> deleteAll() async {
    for (final f in [_snapshot, _journal]) {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    generation = 0;
    journalLines = 0;
    journalBytes = 0;
  }
}
