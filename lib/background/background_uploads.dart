import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// The service has nothing to do itself: it exists so Android keeps the app
/// running (with a notification) while uploads continue with the screen off.
@pragma('vm:entry-point')
void backgroundStartCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveHandler());
}

class _KeepAliveHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

class BackgroundUploads {
  static bool _ready = false;
  static bool _starting = false;
  static bool get supported => Platform.isAndroid;

  static void init() {
    if (!supported || _ready) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'gramdrive_uploads',
        channelName: 'GramDrive uploads',
        channelDescription: 'Shown while GramDrive is uploading in the background.',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
    _ready = true;
  }

  /// Asks for the notification permission and for exemption from battery
  /// saving, which Android otherwise uses to stop long uploads.
  static Future<void> requestPermissions() async {
    if (!supported) return;
    if (await FlutterForegroundTask.checkNotificationPermission() !=
        NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    if (!await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    }
  }

  /// Shows or updates the notification, starting the service if needed.
  static Future<void> show(String text) async {
    if (!supported || !_ready || _starting) return;
    _starting = true;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'GramDrive is uploading',
          notificationText: text,
        );
      } else {
        await FlutterForegroundTask.startService(
          serviceId: 4217,
          notificationTitle: 'GramDrive is uploading',
          notificationText: text,
          callback: backgroundStartCallback,
        );
      }
    } catch (_) {
      // Uploads still work in the foreground without the service.
    } finally {
      _starting = false;
    }
  }

  static Future<void> stop() async {
    if (!supported || !_ready) return;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}
  }
}
