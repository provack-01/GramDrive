import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../dav/mount_manager.dart';
import 'sources.dart';
import 'takeout.dart';

/// Something went wrong with rclone or the sign-in, in words a person can read.
class RcloneException implements Exception {
  RcloneException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Runs rclone, a well-known open-source program that can read OneDrive (and
/// many other clouds). GramDrive only runs one rclone command at a time and
/// keeps the number of requests low, so OneDrive does not slow it down.
///
/// The sign-in lives in a private settings file of its own, only while an
/// import is going on, and is removed afterwards.
class RcloneTool {
  RcloneTool({required this.configFile, String? remoteRoot})
      : remoteRoot = remoteRoot ?? '$remoteName:';

  final File configFile;
  static const remoteName = 'gdimport';

  /// Where files are read from. "gdimport:" for OneDrive; a plain folder in
  /// tests.
  final String remoteRoot;

  static bool get supported => Platform.isWindows || Platform.isMacOS;

  bool get signedIn => configFile.existsSync();

  String? _path;

  /// Where rclone is, if it is installed.
  Future<String?> find() async {
    if (_path != null && File(_path!).existsSync()) return _path;
    if (Platform.isWindows) {
      _path = await MountManager().findRclone();
    } else {
      for (final c in const [
        '/opt/homebrew/bin/rclone',
        '/usr/local/bin/rclone',
        '/usr/bin/rclone',
      ]) {
        if (File(c).existsSync()) return _path = c;
      }
      try {
        final r = await Process.run('which', ['rclone']);
        final first = '${r.stdout}'.trim();
        if (r.exitCode == 0 && first.isNotEmpty) _path = first;
      } catch (_) {}
    }
    return _path;
  }

  /// Installs rclone for the owner. Windows asks permission once. On a Mac
  /// it has to be installed with Homebrew (`brew install rclone`).
  Future<String> install() async {
    if (!Platform.isWindows) {
      return 'Install rclone first: open Terminal and run  brew install rclone';
    }
    try {
      final r = await Process.run('winget', [
        'install', '-e', '--id', 'Rclone.Rclone', '--source', 'winget',
        '--accept-package-agreements', '--accept-source-agreements', '--silent',
      ]);
      if (r.exitCode != 0 && r.exitCode != -1978335135) {
        return 'Could not install rclone (code ${r.exitCode}).';
      }
      _path = null;
      return await find() == null
          ? 'rclone was installed but could not be found. Restart GramDrive.'
          : 'rclone is ready.';
    } catch (e) {
      return 'Windows could not install rclone automatically: $e';
    }
  }

  Future<String> _need() async {
    final path = await find();
    if (path == null) throw RcloneException('rclone is not installed yet.');
    return path;
  }

  /// Settings that keep the number of requests low and retry politely.
  static const _gentle = [
    '--tpslimit', '4',
    '--tpslimit-burst', '4',
    '--retries', '10',
    '--low-level-retries', '20',
  ];

  List<String> _base() => ['--config', configFile.path, ..._gentle];

  // ---- Signing in ------------------------------------------------------------

  /// Opens the Microsoft sign-in in the browser and saves the result. Gives
  /// up after five minutes. [clientId] and [clientSecret] are optional: your
  /// own app registration, which OneDrive slows down less than the shared one.
  Future<void> signInOneDrive({String clientId = '', String clientSecret = ''}) async {
    final rclone = await _need();
    final proc = await Process.start(rclone, [
      'authorize',
      'onedrive',
      if (clientId.isNotEmpty) ...[clientId, clientSecret],
    ]);
    final out = StringBuffer();
    final done = Completer<void>();
    void listen(Stream<List<int>> s) => s.transform(utf8.decoder).listen((t) {
          out.write(t);
          if (out.toString().contains('<---End paste') && !done.isCompleted) done.complete();
        });
    listen(proc.stdout);
    listen(proc.stderr);
    proc.exitCode.then((_) {
      if (!done.isCompleted) done.complete();
    });
    await done.future.timeout(const Duration(minutes: 5), onTimeout: () {
      proc.kill();
    });
    proc.kill();
    final text = out.toString();
    final a = text.indexOf('--->');
    final b = text.indexOf('<---End paste');
    if (a < 0 || b < 0 || b < a) {
      throw RcloneException('The sign-in was not finished. Try again.');
    }
    final token = text.substring(a + 4, b).trim();
    final Map<String, dynamic> parsed;
    try {
      parsed = (jsonDecode(token) as Map).cast<String, dynamic>();
    } catch (_) {
      throw RcloneException('The sign-in answer could not be read.');
    }
    final access = parsed['access_token'] as String?;
    if (access == null) throw RcloneException('The sign-in did not give access.');

    // Which OneDrive is it (personal or work)?
    final info = await _graph('https://graph.microsoft.com/v1.0/me/drive', access);
    final id = info['id'] as String?;
    final type = info['driveType'] as String?;
    if (id == null || type == null) {
      throw RcloneException('Could not find your OneDrive.');
    }
    await configFile.parent.create(recursive: true);
    await configFile.writeAsString('''
[$remoteName]
type = onedrive
token = ${jsonEncode(parsed)}
drive_id = $id
drive_type = $type
${clientId.isEmpty ? '' : 'client_id = $clientId\n'}${clientSecret.isEmpty ? '' : 'client_secret = $clientSecret\n'}''');
    // A quick look proves it works.
    final r = await Process.run(rclone, ['lsf', '$remoteName:', '--max-depth', '1', ..._base()]);
    if (r.exitCode != 0) {
      await signOut();
      throw RcloneException('OneDrive did not let GramDrive in: ${_lastLine(r.stderr)}');
    }
  }

  Future<Map<String, dynamic>> _graph(String url, String token) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('Authorization', 'Bearer $token');
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        throw RcloneException('Microsoft answered ${res.statusCode}.');
      }
      return (jsonDecode(body) as Map).cast<String, dynamic>();
    } on SocketException {
      throw RcloneException('Could not reach Microsoft. Check the internet connection.');
    } finally {
      client.close();
    }
  }

  /// Forgets the sign-in (the settings file is deleted).
  Future<void> signOut() async {
    try {
      if (await configFile.exists()) await configFile.delete();
    } catch (_) {}
  }

  // ---- Reading ---------------------------------------------------------------

  String _lastLine(Object? text) {
    final lines = '$text'.trim().split(RegExp(r'[\r\n]+'));
    return lines.isEmpty ? '' : lines.last;
  }

  /// The folders at the top of the OneDrive.
  Future<List<String>> topFolders() async {
    final rclone = await _need();
    final r = await Process.run(
      rclone,
      ['lsf', remoteRoot, '--dirs-only', '--max-depth', '1', ..._base()],
      stdoutEncoding: utf8,
    );
    if (r.exitCode != 0) throw RcloneException('Could not list OneDrive: ${_lastLine(r.stderr)}');
    return [
      for (final l in '${r.stdout}'.split(RegExp(r'[\r\n]+')))
        if (l.trim().isNotEmpty) l.trim().replaceAll(RegExp(r'/$'), ''),
    ];
  }

  /// Every file under [folder] ('' means only the files at the very top).
  Future<List<ExportFile>> listFiles(String folder) async {
    final rclone = await _need();
    final remote = folder.isEmpty ? remoteRoot : '$remoteRoot$folder';
    final r = await Process.run(
      rclone,
      [
        'lsjson', remote, '--files-only', '--no-mimetype',
        if (folder.isNotEmpty) '--recursive',
        ..._base(),
      ],
      stdoutEncoding: utf8,
    );
    if (r.exitCode != 0) {
      throw RcloneException('Could not list "$folder": ${_lastLine(r.stderr)}');
    }
    final list = jsonDecode('${r.stdout}'.trim().isEmpty ? '[]' : '${r.stdout}') as List;
    final out = <ExportFile>[];
    for (final j in list) {
      final m = (j as Map).cast<String, dynamic>();
      if (m['IsDir'] == true) continue;
      final path = m['Path'] as String? ?? m['Name'] as String? ?? '';
      if (path.isEmpty) continue;
      out.add(ExportFile(
        folder.isEmpty ? path : '$folder/$path',
        ((m['Size'] as num?) ?? 0).toInt().clamp(0, 1 << 62),
        modified: DateTime.tryParse('${m['ModTime']}'),
      ));
    }
    return out;
  }

  /// Downloads one file. A single rclone command runs at a time.
  Future<void> copyTo(String path, File dest) async {
    final rclone = await _need();
    await dest.parent.create(recursive: true);
    final r = await Process.run(rclone, ['copyto', '$remoteRoot$path', dest.path, ..._base()]);
    if (r.exitCode != 0) {
      throw RcloneException(_lastLine(r.stderr).isEmpty
          ? 'rclone stopped with code ${r.exitCode}'
          : _lastLine(r.stderr));
    }
  }

  static File configIn(String supportDir) => File(p.join(supportDir, 'import_cloud.conf'));
}

/// A cloud (OneDrive) read through rclone, shown to the importer like a folder.
class RcloneSource extends ImportSource {
  RcloneSource(this.tool, this.folders, {this.name = 'OneDrive'});
  final RcloneTool tool;

  /// Top-level folders to bring in. An empty name stands for the loose files
  /// at the top.
  final List<String> folders;
  final String name;

  @override
  String get label => name;

  @override
  Future<List<ExportFile>> list() async {
    final out = <ExportFile>[];
    for (final f in folders) {
      out.addAll(await tool.listFiles(f));
    }
    return out;
  }

  @override
  File? localFile(String path) => null;

  @override
  Future<String?> readText(String path) async => null;

  @override
  Future<void> extractTo(String path, File dest) => tool.copyTo(path, dest);

  @override
  Future<void> close() async {}
}
