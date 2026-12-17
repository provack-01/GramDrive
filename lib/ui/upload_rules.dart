import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../drive/auto_file.dart';
import '../drive/drive_controller.dart';
import '../drive/health_check.dart';
import '../drive/upload_policy.dart';
import '../platform/desktop_shell.dart';
import 'sections.dart';

String _gb(int bytes) => (bytes / (1024 * 1024 * 1024)).toStringAsFixed(1);

/// When and how much GramDrive may upload, and how it keeps you informed.
class UploadRulesSection extends StatelessWidget {
  const UploadRulesSection({super.key, required this.drive});
  final DriveController drive;

  UploadPolicy get p => drive.policy;

  Future<void> _pickTime(BuildContext context, bool start) async {
    final minute = start ? p.fromMinute : p.toMinute;
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
      helpText: start ? 'Start uploading at' : 'Stop uploading at',
    );
    if (t == null) return;
    if (start) {
      p.fromMinute = t.hour * 60 + t.minute;
    } else {
      p.toMinute = t.hour * 60 + t.minute;
    }
    await drive.savePolicy();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final phone = Platform.isAndroid || Platform.isIOS;
    final custom = p.customCapGb != null;
    final capGb = (p.customCapGb ?? 35).clamp(1, UploadPolicy.maxCapGb);
    final hold = drive.holdReason;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader('Upload rules'),
      const SizedBox(height: 4),
      Text(
        'Decide when GramDrive may upload. Anything waiting simply carries on '
        'by itself when the rules allow it again.',
        style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75), height: 1.4),
      ),
      if (hold.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: StatusDot(on: false, label: hold),
        ),
      const SizedBox(height: 8),
      SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        secondary: const Icon(Icons.wifi),
        title: const Text('Wi-Fi only'),
        subtitle: const Text('Never use mobile data for uploads.'),
        value: p.wifiOnly,
        onChanged: (v) {
          p.wifiOnly = v;
          drive.savePolicy();
        },
      ),
      if (phone)
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          secondary: const Icon(Icons.battery_charging_full),
          title: const Text('Only while charging'),
          subtitle: const Text('Saves your battery during big backups.'),
          value: p.chargingOnly,
          onChanged: (v) {
            p.chargingOnly = v;
            drive.savePolicy();
          },
        ),
      SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        secondary: const Icon(Icons.bedtime_outlined),
        title: const Text('Only at certain hours'),
        subtitle: Text(p.scheduleOn
            ? 'Uploads run from ${formatMinute(p.fromMinute)} to ${formatMinute(p.toMinute)}.'
            : 'For example at night, while you sleep.'),
        value: p.scheduleOn,
        onChanged: (v) {
          p.scheduleOn = v;
          drive.savePolicy();
        },
      ),
      if (p.scheduleOn)
        Padding(
          padding: const EdgeInsets.only(left: 56, bottom: 8),
          child: Wrap(spacing: 12, children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.schedule),
              label: Text('From ${formatMinute(p.fromMinute)}'),
              onPressed: () => _pickTime(context, true),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.schedule),
              label: Text('Until ${formatMinute(p.toMinute)}'),
              onPressed: () => _pickTime(context, false),
            ),
          ]),
        ),
      SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        secondary: const Icon(Icons.spa_outlined),
        title: const Text('Gentle pace'),
        subtitle: const Text(
            'Rest 30 to 90 seconds between files instead of 5 to 15. Slower, '
            'and the most careful way to treat your accounts.'),
        value: p.gentle,
        onChanged: (v) {
          p.gentle = v;
          drive.savePolicy();
        },
      ),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: const Icon(Icons.speed),
        title: const Text('Daily limit'),
        subtitle: Text(
          'Today: ${_gb(drive.uploadedToday)} GB of ${_gb(drive.dailyCap)} GB, '
          'counting all your devices. '
          '${custom ? 'You set this limit.' : 'Chosen automatically: it starts small and grows over the first week.'}',
        ),
        trailing: SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, label: Text('Auto')),
            ButtonSegment(value: true, label: Text('Mine')),
          ],
          selected: {custom},
          onSelectionChanged: (s) {
            p.customCapGb = s.first ? (drive.autoCap / (1024 * 1024 * 1024)).round() : null;
            drive.savePolicy();
          },
        ),
      ),
      if (custom)
        Padding(
          padding: const EdgeInsets.only(left: 56, right: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Slider(
                  min: 1,
                  max: UploadPolicy.maxCapGb.toDouble(),
                  divisions: UploadPolicy.maxCapGb - 1,
                  label: '$capGb GB',
                  value: capGb.toDouble(),
                  onChanged: (v) {
                    p.customCapGb = v.round();
                    drive.refresh();
                  },
                  onChangeEnd: (_) => drive.savePolicy(),
                ),
              ),
              SizedBox(width: 64, child: Text('$capGb GB', textAlign: TextAlign.end)),
            ]),
            if (capGb > 35)
              Text(
                'Above 35 GB a day is more than the automatic limit and raises '
                'the chance that Telegram notices heavy use. It is your choice.',
                style: TextStyle(color: scheme.error, fontSize: 12.5, height: 1.35),
              ),
          ]),
        ),
      const SectionHeader('Filing'),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: const Icon(Icons.calendar_month_outlined),
        title: const Text('File new uploads by date'),
        subtitle: const Text(
            'Files you add are put into Year / Month folders, using the date '
            'a picture was taken. For example 2026 / 03 March, inside the '
            'folder you upload to. Folders you upload whole are left as they are.'),
        trailing: DropdownButton<AutoFileMode>(
          value: drive.autoFileMode,
          items: const [
            DropdownMenuItem(value: AutoFileMode.off, child: Text('Off')),
            DropdownMenuItem(value: AutoFileMode.media, child: Text('Pictures and videos')),
            DropdownMenuItem(value: AutoFileMode.all, child: Text('All files')),
          ],
          onChanged: (v) {
            if (v != null) drive.setUi('autoFile', v.name);
          },
        ),
      ),
      const SectionHeader('Messages and tray'),
      SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        secondary: const Icon(Icons.notifications_outlined),
        title: const Text('Tell me when uploads finish or fail'),
        subtitle: const Text('A short message in your notifications.'),
        value: drive.state.ui['notify'] != 'false',
        onChanged: (v) => drive.setUi('notify', '$v'),
      ),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: const Icon(Icons.health_and_safety_outlined),
        title: const Text('Check my drive by itself'),
        subtitle: Text(
          '${drive.state.ui['lastAutoCheckText'] ?? 'Proves every copy is still in Telegram and restores a few files, when nothing is uploading.'}'
          '${drive.state.ui['lastAutoCheck'] == null ? '' : '\nLast check: ${drive.state.ui['lastAutoCheck']!.substring(0, 10)}'}',
        ),
        isThreeLine: drive.state.ui['lastAutoCheck'] != null,
        trailing: DropdownButton<CheckEvery>(
          value: checkEveryOf(drive.state.ui['healthEvery']),
          items: const [
            DropdownMenuItem(value: CheckEvery.monthly, child: Text('Monthly')),
            DropdownMenuItem(value: CheckEvery.weekly, child: Text('Weekly')),
            DropdownMenuItem(value: CheckEvery.off, child: Text('Off')),
          ],
          onChanged: (v) {
            if (v != null) drive.setUi('healthEvery', v.name);
          },
        ),
      ),
      if (DesktopShell.supported)
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: const Icon(Icons.move_to_inbox_outlined),
          title: const Text('When I close the window'),
          subtitle: const Text('GramDrive can keep uploading from the tray icon.'),
          trailing: DropdownButton<String>(
            value: const {'auto', 'always', 'never'}.contains(drive.state.ui['trayClose'])
                ? drive.state.ui['trayClose']
                : 'auto',
            items: const [
              DropdownMenuItem(value: 'auto', child: Text('Keep going if busy')),
              DropdownMenuItem(value: 'always', child: Text('Always keep in tray')),
              DropdownMenuItem(value: 'never', child: Text('Quit')),
            ],
            onChanged: (v) {
              if (v != null) drive.setUi('trayClose', v);
            },
          ),
        ),
    ]);
  }
}
