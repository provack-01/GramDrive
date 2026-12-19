import 'dart:async';
import 'dart:io';

import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../drive/drive_controller.dart';

/// Lets GramDrive appear in Android's share sheet, so photos, videos and
/// files can be sent to it straight from the Gallery or any other app,
/// instead of only through "Add files" inside GramDrive itself.
class ShareIntent {
  ShareIntent(this.drive) {
    drive.addListener(_flush);
  }

  final DriveController drive;
  final List<String> _pending = [];
  StreamSubscription<List<SharedMediaFile>>? _sub;

  static bool get supported => Platform.isAndroid;

  /// Picks up anything shared in while the app was closed, then starts
  /// watching for shares that arrive while it is running.
  void start() {
    if (!supported) return;
    ReceiveSharingIntent.instance.getInitialMedia().then(_queue);
    _sub = ReceiveSharingIntent.instance.getMediaStream().listen(_queue);
  }

  void stop() {
    _sub?.cancel();
    drive.removeListener(_flush);
  }

  void _queue(List<SharedMediaFile> files) {
    if (files.isEmpty) return;
    _pending.addAll([
      for (final f in files)
        if (f.type == SharedMediaType.image ||
            f.type == SharedMediaType.video ||
            f.type == SharedMediaType.file)
          f.path,
    ]);
    unawaited(ReceiveSharingIntent.instance.reset());
    _flush();
  }

  /// Shared files arrive before sign-in finishes, so they wait here until
  /// the drive is actually ready to take them.
  void _flush() {
    if (_pending.isEmpty || !drive.isSetUp) return;
    final paths = List<String>.of(_pending);
    _pending.clear();
    unawaited(drive.addFiles(paths));
  }
}
