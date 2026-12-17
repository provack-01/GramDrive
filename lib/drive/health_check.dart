/// How often the drive checks itself.
enum CheckEvery { off, weekly, monthly }

CheckEvery checkEveryOf(String? saved) => CheckEvery.values.firstWhere(
      (c) => c.name == saved,
      orElse: () => CheckEvery.monthly,
    );

/// Whether an automatic check is due. A check that has never run is due.
bool isCheckDue({
  required DateTime? last,
  required DateTime now,
  required CheckEvery every,
}) {
  if (every == CheckEvery.off) return false;
  if (last == null) return true;
  final gap = every == CheckEvery.weekly ? const Duration(days: 7) : const Duration(days: 30);
  return now.difference(last) >= gap;
}

/// The outcome of an automatic check, in words for a notification.
class HealthReport {
  HealthReport({
    required this.at,
    required this.attention,
    required this.backupsClean,
    required this.partsChecked,
    required this.restorePassed,
    required this.restoreFailed,
    required this.files,
  });

  final DateTime at;

  /// Things "Check my drive" says need attention.
  final int attention;
  final bool backupsClean;
  final int partsChecked;
  final int restorePassed;
  final int restoreFailed;
  final int files;

  bool get healthy => attention == 0 && backupsClean && restoreFailed == 0;

  String get headline => healthy
      ? 'Your drive is healthy'
      : 'Your drive needs attention';

  String get detail {
    final lines = <String>[
      if (attention > 0) '$attention thing${attention == 1 ? '' : 's'} to look at in Check my drive.',
      if (!backupsClean) 'Some copies are missing from Telegram.',
      if (restoreFailed > 0) '$restoreFailed test restore${restoreFailed == 1 ? '' : 's'} failed.',
    ];
    if (healthy) {
      final tested = restorePassed > 0 ? ' $restorePassed files were restored and checked.' : '';
      return 'All $files files are in place.$tested';
    }
    return lines.join(' ');
  }
}
