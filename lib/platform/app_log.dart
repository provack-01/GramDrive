import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Hides what must never leave this device from a piece of log text: long
/// keys and hashes, tokens, e-mail addresses, phone numbers and the user name
/// inside folder paths.
String redactLog(String text) {
  var s = text;
  s = s.replaceAllMapped(RegExp(r'\b(basic|bearer)\s+\S+', caseSensitive: false), (m) => '${m[1]} [hidden]');
  s = s.replaceAllMapped(
    RegExp(r'(bearer|token|password|passphrase|secret|api_hash|authorization)(["\x27:=\s]+)\S+', caseSensitive: false),
    (m) => '${m[1]}${m[2]}[hidden]',
  );
  s = s.replaceAll(RegExp(r'[A-Za-z0-9+/_-]{40,}={0,2}'), '[long value hidden]');
  s = s.replaceAll(RegExp(r'\b[0-9a-fA-F]{32,}\b'), '[hash hidden]');
  s = s.replaceAll(RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+'), '[email hidden]');
  s = s.replaceAll(RegExp(r'\+\d[\d\s-]{7,}\d'), '[phone hidden]');
  s = s.replaceAllMapped(
    RegExp(r'([A-Za-z]:[\\/]+Users[\\/]+)[^\\/\s]+', caseSensitive: false),
    (m) => '${m[1]}[user]',
  );
  s = s.replaceAllMapped(RegExp(r'(/(?:home|Users)/)[^/\s]+'), (m) => '${m[1]}[user]');
  return s;
}

/// A small log file for finding out what went wrong. It stays on this device;
/// "copy for a bug report" gives a cleaned copy.
class AppLog {
  static File? _file;
  static const _limit = 1024 * 1024;

  static Future<File> _open() async {
    final dir = await getApplicationSupportDirectory();
    return _file ??= File(p.join(dir.path, 'gramdrive.log'));
  }

  static Future<String> folder() async => (await _open()).parent.path;

  static Future<void> write(String message, {String level = 'info'}) async {
    try {
      final f = await _open();
      if (await f.exists() && await f.length() > _limit) {
        final old = File('${f.path}.1');
        if (await old.exists()) await old.delete();
        await f.rename(old.path);
      }
      await f.writeAsString(
        '${DateTime.now().toIso8601String()} [$level] ${redactLog(message)}\n',
        mode: FileMode.append,
      );
    } catch (_) {
      // Logging must never be the thing that breaks the app.
    }
  }

  /// The last part of the log, cleaned for sharing.
  static Future<String> forReport({int bytes = 200 * 1024}) async {
    try {
      final f = await _open();
      if (!await f.exists()) return 'The log is empty.';
      final raf = await f.open();
      try {
        final length = await raf.length();
        final start = length > bytes ? length - bytes : 0;
        await raf.setPosition(start);
        final data = await raf.read(length - start);
        return redactLog(String.fromCharCodes(data));
      } finally {
        await raf.close();
      }
    } catch (e) {
      return 'The log could not be read: $e';
    }
  }
}
