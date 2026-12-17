import 'dart:async';
import 'dart:io';

import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';

import '../drive/drive_controller.dart';
import 'notifier.dart';

/// The tray icon and the "keep going when the window is closed" behaviour.
/// Windows only for now: it is where a window is most often closed while
/// uploads are still running.
class DesktopShell with TrayListener, WindowListener {
  DesktopShell(this.drive);

  final DriveController drive;
  bool _started = false;
  bool _told = false;
  String _lastSummary = '';

  static bool get supported => Platform.isWindows;

  /// 'auto' (default): closing the window hides it only while uploads are
  /// still waiting. 'always': it always hides. 'never': it always quits.
  String get closeMode => drive.state.ui['trayClose'] ?? 'auto';

  bool get _pending => drive.queue
      .any((i) => !i.cancelled && i.status != ItemStatus.done);

  bool get keepInTray => switch (closeMode) {
        'never' || 'false' => false,
        'always' => true,
        _ => _pending,
      };

  Future<void> start() async {
    if (!supported || _started) return;
    _started = true;
    try {
      await windowManager.ensureInitialized();
      await windowManager.setPreventClose(true);
      windowManager.addListener(this);
      trayManager.addListener(this);
      await trayManager.setIcon('assets/tray/tray.ico');
      await trayManager.setToolTip('GramDrive');
      await _buildMenu();
      drive.addListener(_onDrive);
    } catch (_) {
      // Without the tray the window simply closes as usual.
      _started = false;
      try {
        await windowManager.setPreventClose(false);
      } catch (_) {}
    }
  }

  String _summary() {
    final waiting = drive.queue
        .where((i) => !i.cancelled && i.status != ItemStatus.done)
        .length;
    if (drive.holdReason.isNotEmpty && waiting > 0) {
      return '$waiting waiting: ${drive.holdReason}';
    }
    if (drive.running) return 'Uploading, $waiting left';
    if (waiting > 0) return '$waiting waiting';
    return 'Everything is up to date';
  }

  void _onDrive() {
    final s = _summary();
    if (s == _lastSummary) return;
    _lastSummary = s;
    unawaited(_buildMenu());
  }

  Future<void> _buildMenu() async {
    final busy = drive.running;
    await trayManager.setToolTip('GramDrive: ${_summary()}');
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: 'Open GramDrive'),
      MenuItem.separator(),
      MenuItem(key: 'status', label: _summary(), disabled: true),
      MenuItem(
        key: busy ? 'pause' : 'resume',
        label: busy ? 'Pause uploads' : 'Resume uploads',
      ),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: 'Quit GramDrive'),
    ]));
  }

  Future<void> _open() async {
    await windowManager.show();
    await windowManager.focus();
  }

  // ---- Tray -----------------------------------------------------------------

  @override
  void onTrayIconMouseDown() => _open();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem item) {
    switch (item.key) {
      case 'open':
        _open();
      case 'pause':
        drive.pause();
      case 'resume':
        drive.run();
      case 'quit':
        quit();
    }
  }

  Future<void> quit() async {
    try {
      await windowManager.setPreventClose(false);
      await trayManager.destroy();
    } catch (_) {}
    await windowManager.destroy();
  }

  // ---- Window ---------------------------------------------------------------

  @override
  void onWindowClose() async {
    if (!keepInTray) {
      await quit();
      return;
    }
    await windowManager.hide();
    if (!_told) {
      _told = true;
      await Notifier.show(
        'GramDrive is still running',
        'Uploads carry on in the background. Use the tray icon to open it or quit.',
        id: 21,
      );
    }
  }
}
