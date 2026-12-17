import 'dart:math';

/// When and how GramDrive may upload. These are the owner's own rules; the
/// daily limit and the pacing exist to keep the Telegram accounts safe.
class UploadPolicy {
  UploadPolicy({
    this.wifiOnly = false,
    this.chargingOnly = false,
    this.scheduleOn = false,
    this.fromMinute = 60,
    this.toMinute = 360,
    this.customCapGb,
    this.gentle = false,
  });

  /// Do not upload over mobile data.
  bool wifiOnly;

  /// Only upload while the phone is charging.
  bool chargingOnly;

  /// Only upload between [fromMinute] and [toMinute] (minutes after midnight).
  bool scheduleOn;
  int fromMinute;
  int toMinute;

  /// Your own daily limit in GB, instead of the automatic one.
  int? customCapGb;

  /// Longer pauses between files.
  bool gentle;

  /// The highest limit that can be chosen by hand.
  static const maxCapGb = 200;

  Map<String, dynamic> toJson() => {
        'wifiOnly': wifiOnly,
        'chargingOnly': chargingOnly,
        'scheduleOn': scheduleOn,
        'fromMinute': fromMinute,
        'toMinute': toMinute,
        'customCapGb': customCapGb,
        'gentle': gentle,
      };

  factory UploadPolicy.fromJson(Map<String, dynamic> j) => UploadPolicy(
        wifiOnly: j['wifiOnly'] as bool? ?? false,
        chargingOnly: j['chargingOnly'] as bool? ?? false,
        scheduleOn: j['scheduleOn'] as bool? ?? false,
        fromMinute: ((j['fromMinute'] as num?) ?? 60).toInt().clamp(0, 1439),
        toMinute: ((j['toMinute'] as num?) ?? 360).toInt().clamp(0, 1439),
        customCapGb: (j['customCapGb'] as num?)?.toInt(),
        gentle: j['gentle'] as bool? ?? false,
      );

  /// The daily limit in bytes: yours if set, otherwise [automatic].
  int effectiveCap(int automatic) {
    final gb = customCapGb;
    if (gb == null) return automatic;
    return gb.clamp(1, maxCapGb) * 1024 * 1024 * 1024;
  }

  /// Seconds to rest between two files.
  int gapSeconds(Random random) =>
      gentle ? 30 + random.nextInt(60) : 5 + random.nextInt(10);

  /// Whether [minute] (after midnight) is inside the allowed hours.
  bool inWindow(int minute) {
    if (!scheduleOn || fromMinute == toMinute) return true;
    if (fromMinute < toMinute) {
      return minute >= fromMinute && minute < toMinute;
    }
    // The window runs past midnight, for example 22:00 to 06:00.
    return minute >= fromMinute || minute < toMinute;
  }

  /// The next time the allowed hours start, after [now].
  DateTime nextWindowStart(DateTime now) {
    var t = DateTime(now.year, now.month, now.day, fromMinute ~/ 60, fromMinute % 60);
    if (!t.isAfter(now)) t = t.add(const Duration(days: 1));
    return t;
  }
}

/// What the device is doing right now.
class DeviceConditions {
  const DeviceConditions({
    required this.now,
    this.online = true,
    this.unmetered = true,
    this.onMobileData = false,
    this.charging,
  });

  final DateTime now;
  final bool online;

  /// Wi-Fi or a cable.
  final bool unmetered;
  final bool onMobileData;

  /// Null when the device cannot tell (computers without a battery).
  final bool? charging;
}

class PolicyVerdict {
  const PolicyVerdict.go()
      : allowed = true,
        reason = '',
        retryAfter = Duration.zero;
  const PolicyVerdict.wait(this.reason, this.retryAfter) : allowed = false;

  final bool allowed;
  final String reason;
  final Duration retryAfter;
}

PolicyVerdict evaluatePolicy(UploadPolicy p, DeviceConditions c) {
  if (!c.online) {
    return const PolicyVerdict.wait(
        'Waiting for an internet connection', Duration(minutes: 1));
  }
  if (p.wifiOnly && c.onMobileData && !c.unmetered) {
    return const PolicyVerdict.wait(
        'Waiting for Wi-Fi (mobile data is off limits)', Duration(minutes: 2));
  }
  if (p.chargingOnly && c.charging == false) {
    return const PolicyVerdict.wait(
        'Waiting for the charger', Duration(minutes: 2));
  }
  final minute = c.now.hour * 60 + c.now.minute;
  if (!p.inWindow(minute)) {
    final next = p.nextWindowStart(c.now);
    var wait = next.difference(c.now);
    if (wait > const Duration(minutes: 10)) wait = const Duration(minutes: 10);
    return PolicyVerdict.wait(
        'Resting until ${formatMinute(p.fromMinute)}', wait);
  }
  return const PolicyVerdict.go();
}

String formatMinute(int minute) {
  final h = (minute ~/ 60).toString().padLeft(2, '0');
  final m = (minute % 60).toString().padLeft(2, '0');
  return '$h:$m';
}
