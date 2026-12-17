import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/upload_policy.dart';

DeviceConditions at(int h, int m,
        {bool online = true,
        bool unmetered = true,
        bool mobile = false,
        bool? charging}) =>
    DeviceConditions(
      now: DateTime(2026, 5, 10, h, m),
      online: online,
      unmetered: unmetered,
      onMobileData: mobile,
      charging: charging,
    );

void main() {
  test('everything is allowed by default', () {
    expect(evaluatePolicy(UploadPolicy(), at(12, 0)).allowed, isTrue);
  });

  test('offline waits', () {
    final v = evaluatePolicy(UploadPolicy(), at(12, 0, online: false));
    expect(v.allowed, isFalse);
    expect(v.reason, contains('internet'));
  });

  test('Wi-Fi only blocks mobile data but not Wi-Fi', () {
    final p = UploadPolicy(wifiOnly: true);
    expect(evaluatePolicy(p, at(9, 0, unmetered: false, mobile: true)).allowed, isFalse);
    expect(evaluatePolicy(p, at(9, 0)).allowed, isTrue);
    // Off, mobile data is fine.
    expect(evaluatePolicy(UploadPolicy(), at(9, 0, unmetered: false, mobile: true)).allowed, isTrue);
  });

  test('charging only waits when not charging, and ignores unknown', () {
    final p = UploadPolicy(chargingOnly: true);
    expect(evaluatePolicy(p, at(9, 0, charging: false)).allowed, isFalse);
    expect(evaluatePolicy(p, at(9, 0, charging: true)).allowed, isTrue);
    // A computer without a battery reports nothing and is never blocked.
    expect(evaluatePolicy(p, at(9, 0)).allowed, isTrue);
  });

  test('quiet hours inside one day', () {
    final p = UploadPolicy(scheduleOn: true, fromMinute: 60, toMinute: 360);
    expect(evaluatePolicy(p, at(0, 30)).allowed, isFalse);
    expect(evaluatePolicy(p, at(1, 0)).allowed, isTrue);
    expect(evaluatePolicy(p, at(5, 59)).allowed, isTrue);
    expect(evaluatePolicy(p, at(6, 0)).allowed, isFalse);
  });

  test('quiet hours that run past midnight', () {
    final p = UploadPolicy(scheduleOn: true, fromMinute: 22 * 60, toMinute: 6 * 60);
    expect(evaluatePolicy(p, at(23, 0)).allowed, isTrue);
    expect(evaluatePolicy(p, at(3, 0)).allowed, isTrue);
    expect(evaluatePolicy(p, at(12, 0)).allowed, isFalse);
    expect(evaluatePolicy(p, at(21, 59)).allowed, isFalse);
  });

  test('equal start and end means always', () {
    final p = UploadPolicy(scheduleOn: true, fromMinute: 300, toMinute: 300);
    expect(evaluatePolicy(p, at(12, 0)).allowed, isTrue);
  });

  test('next window start is in the future', () {
    final p = UploadPolicy(scheduleOn: true, fromMinute: 60, toMinute: 360);
    final next = p.nextWindowStart(DateTime(2026, 5, 10, 12, 0));
    expect(next, DateTime(2026, 5, 11, 1, 0));
    expect(p.nextWindowStart(DateTime(2026, 5, 10, 0, 10)), DateTime(2026, 5, 10, 1, 0));
  });

  test('a custom daily limit replaces the automatic one, within bounds', () {
    const gb = 1024 * 1024 * 1024;
    expect(UploadPolicy().effectiveCap(5 * gb), 5 * gb);
    expect(UploadPolicy(customCapGb: 20).effectiveCap(5 * gb), 20 * gb);
    expect(UploadPolicy(customCapGb: 9999).effectiveCap(5 * gb), 200 * gb);
    expect(UploadPolicy(customCapGb: 0).effectiveCap(5 * gb), 1 * gb);
  });

  test('gentle mode rests longer', () {
    final r = Random(1);
    for (var i = 0; i < 50; i++) {
      expect(UploadPolicy().gapSeconds(r), inInclusiveRange(5, 14));
      expect(UploadPolicy(gentle: true).gapSeconds(r), inInclusiveRange(30, 89));
    }
  });

  test('settings survive saving and loading', () {
    final p = UploadPolicy(
      wifiOnly: true,
      chargingOnly: true,
      scheduleOn: true,
      fromMinute: 1320,
      toMinute: 360,
      customCapGb: 12,
      gentle: true,
    );
    final q = UploadPolicy.fromJson(p.toJson());
    expect(q.toJson(), p.toJson());
    // A damaged file gives safe defaults.
    final d = UploadPolicy.fromJson({'fromMinute': 99999});
    expect(d.fromMinute, 1439);
  });
}
