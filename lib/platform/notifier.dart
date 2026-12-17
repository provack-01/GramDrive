import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Short messages from GramDrive in the system's notification area.
class Notifier {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  static bool get supported =>
      Platform.isAndroid || Platform.isWindows || Platform.isMacOS;

  static Future<void> init() async {
    if (!supported || _ready) return;
    try {
      await _plugin.initialize(
        settings: InitializationSettings(
          android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
          macOS: const DarwinInitializationSettings(),
          windows: WindowsSettings().build(),
        ),
      );
      if (Platform.isAndroid) {
        await _plugin
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
      }
      _ready = true;
    } catch (_) {
      // No notifications: everything else keeps working.
    }
  }

  static Future<void> show(String title, String body, {int id = 20}) async {
    if (!_ready) return;
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'gramdrive_events',
            'GramDrive messages',
            channelDescription: 'When uploads finish or need your attention.',
            importance: Importance.defaultImportance,
          ),
          macOS: DarwinNotificationDetails(),
          windows: WindowsNotificationDetails(),
        ),
      );
    } catch (_) {}
  }
}

class WindowsSettings {
  const WindowsSettings();
  WindowsInitializationSettings build() => const WindowsInitializationSettings(
        appName: 'GramDrive',
        appUserModelId: 'app.gramdrive.GramDrive',
        guid: '7f3c1a52-6c4e-4d0a-9a55-3b8d2f1e6a90',
        groupName: 'GramDrive',
      );
}
