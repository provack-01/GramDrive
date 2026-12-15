import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Shows the WebDAV drive as a real drive in "This PC" (Windows) or a volume
/// in Finder (macOS).
///
/// Windows uses rclone with WinFsp, the same pair Tele2Drive uses: WinFsp is
/// the driver that makes a drive letter, and rclone does the caching. Files
/// you open are kept in a local cache so a second open is instant; the cache
/// is deleted when the drive is unmounted, so no decrypted copies stay behind.
class MountManager extends ChangeNotifier {
  Process? _process;
  String? target;
  String message = '';
  bool busy = false;
  final _log = <String>[];

  bool get mounted => _process != null;

  static bool get supported => Platform.isWindows || Platform.isMacOS;

  // ---- Helpers (Windows) -----------------------------------------------------

  /// Where rclone.exe is, if it is installed.
  Future<String?> findRclone() async {
    if (!Platform.isWindows) return null;
    try {
      final r = await Process.run('where', ['rclone']);
      if (r.exitCode == 0) {
        final first = '${r.stdout}'.split(RegExp(r'[\r\n]+')).first.trim();
        if (first.isNotEmpty && File(first).existsSync()) return first;
      }
    } catch (_) {}
    final local = Platform.environment['LOCALAPPDATA'];
    if (local == null) return null;
    final link = File(p.join(local, 'Microsoft', 'WinGet', 'Links', 'rclone.exe'));
    if (link.existsSync()) return link.path;
    final packages = Directory(p.join(local, 'Microsoft', 'WinGet', 'Packages'));
    if (packages.existsSync()) {
      for (final dir in packages.listSync().whereType<Directory>()) {
        if (!p.basename(dir.path).startsWith('Rclone.Rclone')) continue;
        for (final f in dir.listSync(recursive: true).whereType<File>()) {
          if (p.basename(f.path).toLowerCase() == 'rclone.exe') return f.path;
        }
      }
    }
    return null;
  }

  bool get hasWinFsp =>
      Platform.isWindows &&
      (File(r'C:\Program Files (x86)\WinFsp\bin\winfsp-x64.dll').existsSync() ||
          File(r'C:\Program Files\WinFsp\bin\winfsp-x64.dll').existsSync());

  /// Installs WinFsp and rclone with winget. Windows asks for permission.
  Future<String> installHelpers() async {
    if (!Platform.isWindows) return 'Not needed on this system';
    busy = true;
    message = 'Installing WinFsp and rclone…';
    notifyListeners();
    try {
      for (final id in ['WinFsp.WinFsp', 'Rclone.Rclone']) {
        final r = await Process.run('winget', [
          'install', '-e', '--id', id, '--source', 'winget',
          '--accept-package-agreements', '--accept-source-agreements', '--silent',
        ]);
        // 0 = installed; 0x8A150061 = already installed.
        if (r.exitCode != 0 && r.exitCode != -1978335135) {
          message = 'Could not install $id (code ${r.exitCode}).';
          return message;
        }
      }
      message = 'Installed. You can mount the drive now.';
    } catch (e) {
      message = 'winget is not available: $e';
    } finally {
      busy = false;
      notifyListeners();
    }
    return message;
  }

  // ---- Mount ------------------------------------------------------------------

  File _pidFile(Directory work) => File(p.join(work.path, 'mount.pid'));

  /// Ends a drive left behind by an earlier run that did not shut down.
  Future<void> cleanUpStale(Directory work) async {
    final f = _pidFile(work);
    if (await f.exists()) {
      final pid = int.tryParse((await f.readAsString()).trim());
      if (pid != null && Platform.isWindows) {
        await Process.run('taskkill', ['/PID', '$pid', '/F']);
      } else if (pid != null) {
        Process.killPid(pid);
      }
      await f.delete();
    }
  }

  Future<String> mount({
    required int port,
    required String token,
    required Directory work,
    String? preferredLetter,
  }) async {
    if (mounted) return 'Already mounted at $target';
    busy = true;
    message = 'Mounting…';
    notifyListeners();
    try {
      await work.create(recursive: true);
      await cleanUpStale(work);
      return Platform.isWindows
          ? await _mountWindows(port, token, work, preferredLetter)
          : Platform.isMacOS
              ? await _mountMac(port, token)
              : 'Mounting is not available on this system yet';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<String> _mountWindows(
    int port,
    String token,
    Directory work,
    String? preferredLetter,
  ) async {
    var rclone = await findRclone();
    if (rclone == null || !hasWinFsp) {
      // Install what is missing, then carry on without asking again.
      await installHelpers();
      rclone = await findRclone();
      if (rclone == null || !hasWinFsp) {
        message = 'WinFsp or rclone could not be installed. $message';
        return message;
      }
      message = 'Mounting…';
      notifyListeners();
    }
    var letter = preferredLetter;
    if (letter == null || Directory('$letter:\\').existsSync()) {
      letter = null;
      for (final c in 'ZYXWVUTSRQPONMLKJIHGFED'.split('')) {
        if (!Directory('$c:\\').existsSync()) {
          letter = c;
          break;
        }
      }
    }
    if (letter == null) {
      message = 'No free drive letter.';
      return message;
    }
    final cache = Directory(p.join(work.path, 'cache'));
    if (await cache.exists()) await cache.delete(recursive: true);

    final obscured = await Process.run(rclone, ['obscure', token]);
    final args = [
      'mount', ':webdav:', '$letter:',
      '--webdav-url', 'http://127.0.0.1:$port/',
      '--webdav-vendor', 'other',
      '--webdav-user', 'gramdrive',
      '--webdav-pass', '${obscured.stdout}'.trim(),
      '--cache-dir', cache.path,
      '--vfs-cache-mode', 'full', // reads and writes go through a local cache
      '--vfs-cache-max-size', '10G',
      '--vfs-cache-max-age', '12h',
      '--vfs-read-ahead', '128M', // fetch ahead while a file is read in order
      '--vfs-write-back', '5s', // upload shortly after a file is closed
      '--dir-cache-time', '20s',
      '--attr-timeout', '10s',
      '--no-checksum',
      '--volname', 'GramDrive',
      '--no-console',
    ];
    _log.clear();
    final process = await Process.start(rclone, args);
    _process = process;
    await _pidFile(work).writeAsString('${process.pid}');
    process.stderr
        .transform(const SystemEncoding().decoder)
        .listen((s) => _log.add(s.trim()));
    process.stdout.listen((_) {});
    unawaited(process.exitCode.then((code) {
      if (identical(_process, process)) {
        _process = null;
        target = null;
        message = code == 0
            ? 'The drive was unmounted.'
            : 'The drive stopped (code $code). ${_log.take(3).join(' ')}';
        notifyListeners();
      }
    }));

    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (_process == null) {
        return message;
      }
      if (Directory('$letter:\\').existsSync()) {
        target = '$letter:';
        message = 'Mounted as $letter: (open This PC)';
        return message;
      }
    }
    await unmount(work);
    message = 'The drive did not appear. ${_log.take(3).join(' ')}';
    return message;
  }

  Future<String> _mountMac(int port, String token) async {
    final r = await Process.run('osascript', [
      '-e',
      'mount volume "http://gramdrive:$token@127.0.0.1:$port/"',
    ]);
    if (r.exitCode == 0) {
      target = '/Volumes/127.0.0.1';
      message = 'Mounted in Finder.';
    } else {
      message = 'Could not mount: ${r.stderr}';
    }
    return message;
  }

  Future<void> unmount(Directory work) async {
    final process = _process;
    _process = null;
    if (process != null) {
      process.kill();
      try {
        await process.exitCode.timeout(const Duration(seconds: 8));
      } catch (_) {
        if (Platform.isWindows) {
          await Process.run('taskkill', ['/PID', '${process.pid}', '/F']);
        }
      }
    } else if (Platform.isMacOS && target != null) {
      await Process.run('diskutil', ['unmount', 'force', target!]);
    }
    target = null;
    final cache = Directory(p.join(work.path, 'cache'));
    if (await cache.exists()) {
      try {
        await cache.delete(recursive: true);
      } catch (_) {}
    }
    final pid = _pidFile(work);
    if (await pid.exists()) await pid.delete();
    message = 'Unmounted.';
    notifyListeners();
  }
}
