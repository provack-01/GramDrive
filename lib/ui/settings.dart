import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../dav/drive_service.dart';
import '../dav/mount_manager.dart';
import '../drive/auto_backup.dart';
import '../drive/drive_controller.dart';
import '../drive/phone_backup.dart';
import 'phone_backup_card.dart';
import '../import/importer.dart';
import 'import_page.dart';
import 'help_card.dart';
import '../telegram/account.dart';
import 'sections.dart';
import 'upload_rules.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.drive,
    required this.service,
    required this.autoBackup,
    this.phoneBackup,
    this.importJob,
    this.accounts = const [],
  });
  final List<AccountController> accounts;
  final PhoneBackup? phoneBackup;
  final ImportJob? importJob;
  final DriveController drive;
  final DriveService service;
  final AutoBackup autoBackup;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  DriveService get service => widget.service;
  AutoBackup get backup => widget.autoBackup;
  DriveController get drive => widget.drive;

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([service, service.mount, backup, drive]),
      builder: (context, _) {
        if (!drive.isSetUp) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('Set up or recover the drive first.'),
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 120),
          children: [
            const PageHeader(
              'Settings',
              subtitle: 'The drive in This PC and folders that back themselves up.',
            ),
            if (widget.phoneBackup != null && PhoneBackup.supported)
              PhoneBackupCard(backup: widget.phoneBackup!),
            UploadRulesSection(drive: drive),
            _driveCard(context),
            _backupCard(context),
            if (widget.importJob != null && !Platform.isAndroid) _importCard(context),
            HelpCard(accounts: widget.accounts),
          ],
        );
      },
    );
  }

  // ---- Virtual drive ---------------------------------------------------------

  Widget _importCard(BuildContext context) {
    final job = widget.importJob!;
    return ListenableBuilder(
      listenable: job,
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionHeader('Import'),
        ActionTile(
          icon: Icons.move_down_outlined,
          title: 'Import from Google Photos, OneDrive or a folder',
          subtitle: job.busy
              ? 'Importing: ${job.stored} of ${job.total} stored'
              : 'Keeps real dates, albums and stars. Slow and careful on purpose.',
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ImportPage(drive: drive, job: job),
          )),
        ),
      ]),
    );
  }

  Widget _filesAppCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader('Files app'),
      const SizedBox(height: 4),
      Text(
        'Shows GramDrive in your phone\'s own Files app. Open, share or add '
        'files from any app that can pick a file. It works while GramDrive '
        'is open or recently used; if the Files app says it is closed, open '
        'GramDrive once.',
        style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75), height: 1.4),
      ),
      SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        secondary: const Icon(Icons.folder_open),
        title: const Text('Show GramDrive in the Files app'),
        subtitle: Text(service.filesAppOn && service.serverRunning
            ? 'Ready. Look for GramDrive in the Files app side menu.'
            : service.filesAppOn
                ? 'Starting…'
                : 'Off'),
        value: service.filesAppOn,
        onChanged: (v) => service.setFilesApp(v),
      ),
    ]);
  }

  Widget _driveCard(BuildContext context) {
    if (Platform.isAndroid) return _filesAppCard(context);
    final scheme = Theme.of(context).colorScheme;
    final m = service.mount;
    final windows = Platform.isWindows;
    final canMount = MountManager.supported;
    final mounted = m.mounted;
    final running = service.serverRunning;

    final title = mounted
        ? 'Mounted as ${m.target ?? 'a drive'}'
        : running
            ? 'Ready to mount'
            : 'Not mounted';
    final subtitle = mounted
        ? 'Open This PC to use it like any other drive.'
        : running
            ? 'The drive server is running on this computer only.'
            : 'Press Mount to show your files as a drive.';

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader('Drive in This PC'),
      const SizedBox(height: 8),
      Text(
        canMount
            ? 'Copy, open, preview and delete your files with the normal file '
                'manager. Files you copy in are saved at once and sent to '
                'Telegram in the background. Deleted files go to the Trash.'
            : 'Use your files from any WebDAV app on this device. A drive in '
                'the Files app for Android is planned.',
        style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75), height: 1.4),
      ),
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(children: [
          Icon(mounted ? Icons.storage : Icons.storage_outlined,
              color: mounted ? scheme.primary : scheme.outline, size: 28),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              StatusDot(on: mounted || running, label: subtitle),
            ]),
          ),
          const SizedBox(width: 8),
          if (canMount)
            mounted
                ? OutlinedButton(
                    onPressed: m.busy
                        ? null
                        : () async {
                            await service.unmountDrive();
                            service.remember(mounted: false);
                          },
                    child: const Text('Unmount'),
                  )
                : FilledButton(
                    onPressed: m.busy
                        ? null
                        : () async {
                            final msg = await service.mountDrive();
                            service.remember(mounted: service.mount.mounted);
                            _toast(msg);
                          },
                    child: Text(m.busy
                        ? 'Working…'
                        : windows
                            ? 'Mount in This PC'
                            : 'Mount in Finder'),
                  )
          else
            FilledButton(
              onPressed: () async {
                if (running) {
                  await service.stop();
                } else {
                  await service.start();
                }
                service.remember(serverOn: !running);
              },
              child: Text(running ? 'Turn off' : 'Turn on'),
            ),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (v) async {
              switch (v) {
                case 'address':
                  Clipboard.setData(ClipboardData(text: service.address));
                  _toast('Address copied');
                case 'password':
                  Clipboard.setData(ClipboardData(text: service.token ?? ''));
                  _toast('Password copied. The user name is "gramdrive".');
                case 'stop':
                  await service.stop();
                  service.remember(serverOn: false, mounted: false);
              }
            },
            itemBuilder: (context) => [
              if (running) ...const [
                PopupMenuItem(value: 'address', child: Text('Copy address')),
                PopupMenuItem(value: 'password', child: Text('Copy password')),
                PopupMenuItem(value: 'stop', child: Text('Turn the drive off')),
              ] else
                const PopupMenuItem(enabled: false, child: Text('The drive is off')),
            ],
          ),
        ]),
      ),
      if (windows && !m.hasWinFsp && !mounted && m.message.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            'The first time, GramDrive installs WinFsp and rclone for you. '
            'Windows asks for permission once.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      if (m.message.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(m.message, style: Theme.of(context).textTheme.bodySmall),
        ),
      if (mounted)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            'Files you open are cached on this computer while the drive is '
            'mounted. The cache is deleted when you unmount.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
    ]);
  }

  // ---- Auto-backup -----------------------------------------------------------

  Future<bool?> _askOptions(String path, {required bool encrypt}) async {
    var includeExisting = true;
    var wantEncrypt = encrypt && drive.crypto != null;
    return showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Back up this folder'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(path),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Include files already in the folder'),
                value: includeExisting,
                onChanged: (v) => setLocal(() => includeExisting = v ?? true),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Encrypt these files'),
                subtitle: drive.crypto == null
                    ? const Text('Set up and unlock encryption first')
                    : null,
                value: wantEncrypt,
                onChanged: drive.crypto == null
                    ? null
                    : (v) => setLocal(() => wantEncrypt = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                _chosenExisting = includeExisting;
                _chosenEncrypt = wantEncrypt;
                Navigator.pop(context, true);
              },
              child: const Text('Back up'),
            ),
          ],
        ),
      ),
    );
  }

  bool _chosenExisting = true;
  bool _chosenEncrypt = false;

  Future<void> _addFolder() async {
    final path = await FilePicker.getDirectoryPath();
    if (path == null) return;
    if (await _askOptions(path, encrypt: false) != true) return;
    await backup.add(path,
        encrypt: _chosenEncrypt, includeExisting: _chosenExisting);
    _toast('Added. New files will be backed up automatically.');
  }

  Future<void> _addCamera() async {
    final result = await [Permission.photos, Permission.videos, Permission.storage]
        .request();
    final allowed =
        result.values.any((s) => s.isGranted || s.isLimited);
    if (!allowed) {
      _toast('Allow access to photos and videos to back up the camera folder.');
      return;
    }
    const path = '/storage/emulated/0/DCIM/Camera';
    if (!Directory(path).existsSync()) {
      _toast('The camera folder was not found. Use "Add folder" instead.');
      return;
    }
    if (await _askOptions(path, encrypt: false) != true) return;
    await backup.add(path,
        name: 'Camera',
        encrypt: _chosenEncrypt,
        includeExisting: _chosenExisting);
    _toast('Camera photos and videos will be backed up automatically.');
  }

  Widget _backupCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader(
        'Auto-backup',
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (backup.watches.isNotEmpty)
            TextButton.icon(
              onPressed: backup.scanning
                  ? null
                  : () async {
                      final n = await backup.scanNow();
                      _toast(n > 0 ? '$n files queued' : backup.status);
                    },
              icon: backup.scanning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: 18),
              label: Text(backup.scanning ? 'Checking…' : 'Check now'),
            ),
          const SizedBox(width: 4),
          FilledButton.tonalIcon(
            onPressed: _addFolder,
            icon: const Icon(Icons.add),
            label: const Text('Add folder'),
          ),
        ]),
      ),
      const SizedBox(height: 8),
      Text(
        Platform.isAndroid
            ? 'New photos and videos are uploaded while GramDrive is open or '
                'uploading, a few minutes after they stop changing.'
            : 'New and changed files in these folders upload by themselves, a '
                'few minutes after they stop changing. The same daily limit and '
                'mirroring apply.',
        style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75), height: 1.4),
      ),
      const SizedBox(height: 8),
      if (Platform.isAndroid && !backup.watches.any((w) => w.name == 'Camera'))
        ActionTile(
          icon: Icons.photo_camera_outlined,
          title: 'Back up camera photos and videos',
          subtitle: 'The quickest way to protect what you shoot on this phone.',
          onTap: _addCamera,
        ),
      if (backup.watches.isEmpty && !Platform.isAndroid)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: Column(children: [
              Icon(Icons.folder_copy_outlined, size: 36, color: scheme.outline),
              const SizedBox(height: 8),
              const Text('No folders yet. Add one to back it up automatically.'),
            ]),
          ),
        ),
      for (final w in backup.watches)
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(w.encrypt ? Icons.lock_outline : Icons.folder_outlined),
          title: Text(w.name),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(w.path, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (w.status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: StatusDot(on: w.status == 'Up to date', label: w.status),
              ),
          ]),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Switch(
              value: w.enabled,
              onChanged: (v) => backup.update(w, enabled: v),
            ),
            PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (v) {
                if (v == 'encrypt') backup.update(w, encrypt: !w.encrypt);
                if (v == 'remove') backup.remove(w);
              },
              itemBuilder: (context) => [
                CheckedPopupMenuItem(
                  value: 'encrypt',
                  checked: w.encrypt,
                  enabled: drive.crypto != null,
                  child: const Text('Encrypt these files'),
                ),
                const PopupMenuItem(value: 'remove', child: Text('Stop backing this folder up')),
              ],
            ),
          ]),
        ),
      if (backup.status.isNotEmpty && backup.watches.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: StatusDot(on: backup.status == 'Up to date', label: backup.status),
        ),
    ]);
  }
}
