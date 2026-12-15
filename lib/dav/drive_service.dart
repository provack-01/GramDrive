import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../drive/drive_controller.dart';
import 'dav_server.dart';
import 'drive_backend.dart';
import 'mount_manager.dart';

/// Runs the local WebDAV server and, on Windows and macOS, the drive that
/// shows it in the file manager.
class DriveService extends ChangeNotifier {
  DriveService(this.drive);

  final DriveController drive;
  final mount = MountManager();
  DavServer? _server;
  String? _token;
  Directory? _work;
  static const _storage = FlutterSecureStorage();

  bool get serverRunning => _server?.running ?? false;
  int get port => _server?.port ?? 0;
  String? get token => _token;

  /// The address and login for any WebDAV client.
  String get address => 'http://127.0.0.1:$port/';

  Future<Directory> _workDir() async {
    final root = await getApplicationSupportDirectory();
    return _work ??= Directory(p.join(root.path, 'drive'))..createSync(recursive: true);
  }

  Future<String> _loadToken() async {
    var t = await _storage.read(key: 'dav_token');
    if (t == null) {
      final r = Random.secure();
      t = base64Url.encode(List<int>.generate(24, (_) => r.nextInt(256)));
      await _storage.write(key: 'dav_token', value: t);
    }
    return t;
  }

  Future<void> start() async {
    if (serverRunning) return;
    final work = await _workDir();
    _token ??= await _loadToken();
    _server = DavServer(
      DriveDavBackend(drive),
      token: _token!,
      stagingDir: Directory(p.join(work.path, 'staging')),
    );
    final wanted = int.tryParse(drive.state.ui['davPort'] ?? '') ?? 8421;
    final actual = await _server!.start(port: wanted);
    drive.setUi('davPort', '$actual');
    notifyListeners();
  }

  Future<void> stop() async {
    if (mount.mounted) await mount.unmount(await _workDir());
    await _server?.stop();
    _server = null;
    notifyListeners();
  }

  Future<String> mountDrive() async {
    await start();
    final msg = await mount.mount(
      port: port,
      token: _token!,
      work: await _workDir(),
      preferredLetter: drive.state.ui['davLetter'],
    );
    // After one successful mount the drive comes back by itself every time
    // GramDrive starts.
    drive.driveRoot = mount.mounted ? mount.target : null;
    if (mount.mounted) remember(serverOn: true, mounted: true);
    notifyListeners();
    return msg;
  }

  Future<void> unmountDrive() async {
    drive.driveRoot = null;
    await mount.unmount(await _workDir());
    notifyListeners();
  }

  /// Called at start-up: ends a drive left behind by a crash, and brings the
  /// drive back if it was on when the app last closed.
  Future<void> resume() async {
    await mount.cleanUpStale(await _workDir());
    if (drive.state.ui['davAuto'] == 'true' && drive.isSetUp) {
      await start();
      if (MountManager.supported && drive.state.ui['davMounted'] == 'true') {
        await mountDrive();
      }
    }
  }

  void remember({bool? serverOn, bool? mounted}) {
    if (serverOn != null) drive.setUi('davAuto', '$serverOn');
    if (mounted != null) drive.setUi('davMounted', '$mounted');
  }
}
