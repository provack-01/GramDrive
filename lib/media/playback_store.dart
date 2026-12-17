import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Remembers where each video stopped, on this device only.
class PlaybackStore {
  PlaybackStore._();
  static final instance = PlaybackStore._();

  Map<String, int>? _positions;
  Timer? _saveTimer;

  /// Keeps the file from growing without end.
  static const _limit = 500;

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'playback.json'));
  }

  Future<Map<String, int>> _load() async {
    if (_positions != null) return _positions!;
    final map = <String, int>{};
    try {
      final f = await _file();
      if (await f.exists()) {
        (jsonDecode(await f.readAsString()) as Map)
            .forEach((k, v) => map['$k'] = (v as num).toInt());
      }
    } catch (_) {
      // Damaged file: start again.
    }
    return _positions = map;
  }

  Future<Duration?> positionOf(String id) async {
    final ms = (await _load())[id];
    return ms == null ? null : Duration(milliseconds: ms);
  }

  /// Decides whether a saved spot is worth going back to: not the first
  /// seconds, and not the very end.
  static Duration? worthResuming(Duration? saved, Duration total) {
    if (saved == null) return null;
    if (saved < const Duration(seconds: 8)) return null;
    if (total > Duration.zero && total - saved < const Duration(seconds: 12)) {
      return null;
    }
    return saved;
  }

  Future<void> remember(String id, Duration position) async {
    final map = await _load();
    if (position < const Duration(seconds: 3)) {
      map.remove(id);
    } else {
      map.remove(id); // moves it to the end: newest last
      map[id] = position.inMilliseconds;
    }
    while (map.length > _limit) {
      map.remove(map.keys.first);
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), _write);
  }

  Future<void> forget(String id) async {
    (await _load()).remove(id);
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), _write);
  }

  Future<void> _write() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode(_positions ?? {}));
    } catch (_) {}
  }
}
