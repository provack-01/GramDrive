import 'dart:async';

import '../drive/drive_controller.dart';
import '../drive/health_check.dart';
import '../telegram/account.dart';
import 'notifier.dart';

/// Runs the drive's health check by itself on the chosen schedule, when
/// nothing else is being uploaded, and says how it went.
class HealthScheduler {
  HealthScheduler(this.drive);
  final DriveController drive;

  Timer? _timer;
  bool running = false;
  String progress = '';

  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(hours: 6), (_) => tick());
    // Soon after start-up, once everything has settled.
    Timer(const Duration(minutes: 3), tick);
  }

  void stop() => _timer?.cancel();

  CheckEvery get every => checkEveryOf(drive.state.ui['healthEvery']);

  DateTime? get last => DateTime.tryParse(drive.state.ui['lastAutoCheck'] ?? '')?.toLocal();

  bool get _idle =>
      !drive.running &&
      !drive.rebuilding &&
      !drive.queue.any((i) => !i.cancelled && i.status != ItemStatus.done && i.status != ItemStatus.failed);

  /// Runs the check if it is due (or [force]) and the drive is idle.
  Future<HealthReport?> tick({bool force = false}) async {
    if (running) return null;
    if (!force && !isCheckDue(last: last, now: DateTime.now(), every: every)) return null;
    if (!drive.isSetUp || drive.vault.step != AuthStep.ready || !_idle) return null;
    running = true;
    try {
      final report = await drive.runHealthCheck(progress: (t) => progress = t);
      if (drive.state.ui['notify'] != 'false') {
        await Notifier.show(report.headline, report.detail, id: 23);
      }
      return report;
    } catch (_) {
      // Offline or busy: it simply tries again at the next look.
      return null;
    } finally {
      running = false;
      progress = '';
    }
  }
}
