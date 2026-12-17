import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import '../drive/upload_policy.dart';

final _battery = Battery();

/// Reads what the device is doing now: online or not, Wi-Fi or mobile data,
/// charging or not. A failure to read is treated as "no restriction", so a
/// broken sensor never stops a backup.
Future<DeviceConditions> readDeviceConditions() async {
  var online = true, unmetered = true, mobile = false;
  try {
    final result = await Connectivity().checkConnectivity();
    online = result.isNotEmpty && !result.every((r) => r == ConnectivityResult.none);
    unmetered = result.contains(ConnectivityResult.wifi) ||
        result.contains(ConnectivityResult.ethernet);
    mobile = result.contains(ConnectivityResult.mobile);
  } catch (_) {}
  bool? charging;
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      final s = await _battery.batteryState;
      if (s == BatteryState.charging || s == BatteryState.full) {
        charging = true;
      } else if (s == BatteryState.discharging) {
        charging = false;
      }
    } catch (_) {}
  }
  return DeviceConditions(
    now: DateTime.now(),
    online: online,
    unmetered: unmetered,
    onMobileData: mobile,
    charging: charging,
  );
}
