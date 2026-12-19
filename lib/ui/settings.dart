import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../crypto/crypto_vault.dart';
import '../dav/drive_service.dart';
import '../dav/mount_manager.dart';
import '../drive/auto_backup.dart';
import '../drive/drive_controller.dart';
import '../drive/phone_backup.dart';
import '../export/export_job.dart';
import 'auth/onboarding.dart';
import 'checkup_page.dart';
import 'duplicates_page.dart';
import 'export_page.dart';
import 'phone_backup_card.dart';
import 'help_card.dart';
import 'restore_test_page.dart';
import 'storage_page.dart';
import '../telegram/account.dart';
import 'sections.dart';
import 'upload_rules.dart';

String _formatSize(int bytes) {
  const gb = 1024 * 1024 * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.drive,
    required this.service,
    required this.autoBackup,
    this.phoneBackup,
    this.accounts = const [],
  });
  final List<AccountController> accounts;
  final PhoneBackup? phoneBackup;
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
  late final exportJob = ExportJob(drive);
  bool _resetting = false;

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(
          [service, service.mount, backup, drive, ...widget.accounts]),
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
            _accountSection(context),
            if (widget.phoneBackup != null && PhoneBackup.supported)
              PhoneBackupCard(backup: widget.phoneBackup!),
            UploadRulesSection(drive: drive),
            _driveCard(context),
            _backupCard(context),
            _maintenanceSection(context),
            HelpCard(accounts: widget.accounts),
            _dangerZoneCard(context),
          ],
        );
      },
    );
  }

  // ---- Account -----------------------------------------------------------

  Future<String?> _ask(String title, String label, {bool secret = true}) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          obscureText: secret,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<bool> _sure(String title, String text, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SizedBox(width: 460, child: Text(text)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _setUpEncryption() async {
    final first = await _ask('Choose a passphrase',
        'At least 10 characters. There is no way to reset it.');
    if (first == null) return;
    if (first.length < 10) return _toast('Use at least 10 characters');
    final second = await _ask('Repeat the passphrase', 'Passphrase');
    if (second != first) return _toast('The passphrases did not match');
    _toast('Creating keys…');
    final recovery = await drive.setUpEncryption(first);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Save your recovery key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('If you forget the passphrase, this key is the only '
                'way to open your encrypted files. Store it somewhere safe '
                'and offline. It is shown only once.'),
            const SizedBox(height: 12),
            SelectableText(recovery,
                style: const TextStyle(fontFamily: 'Consolas', fontSize: 16)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: recovery)),
            child: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () {
              // Remembered, so "Check my drive" can tell you did it.
              drive.setUi('recoveryKeySaved', 'true');
              Navigator.pop(context);
            },
            child: const Text('I have saved it'),
          ),
        ],
      ),
    );
  }

  Future<void> _unlock({bool recovery = false}) async {
    final secret = await _ask(
      recovery ? 'Recovery key' : 'Unlock encryption',
      recovery ? 'Recovery key' : 'Passphrase',
      secret: !recovery,
    );
    if (secret == null) return;
    try {
      await drive.unlock(secret, recoveryKey: recovery);
    } on WrongPassphrase {
      _toast('That did not work. Check it and try again.');
    }
  }

  Widget _encryptionTile(BuildContext context) {
    if (!drive.hasEncryption) {
      return ActionTile(
        icon: Icons.lock_open,
        title: 'Encryption',
        subtitle: 'Off. Files are stored as they are. Turn it on to seal them '
            'before they leave this device.',
        trailing: OutlinedButton(
          onPressed: _setUpEncryption,
          child: const Text('Set up'),
        ),
      );
    }
    if (drive.crypto == null) {
      return ActionTile(
        icon: Icons.lock,
        title: 'Encryption is locked',
        subtitle: 'Unlock it to upload encrypted files and see their previews.',
        trailing: Wrap(spacing: 8, children: [
          FilledButton(onPressed: _unlock, child: const Text('Unlock')),
          TextButton(
            onPressed: () => _unlock(recovery: true),
            child: const Text('Use recovery key'),
          ),
        ]),
      );
    }
    return ActionTile(
      icon: Icons.lock,
      title: 'Encrypt new uploads',
      subtitle: drive.encryptNew
          ? 'On. Files are sealed before they leave this device.'
          : 'Off for new uploads. Existing encrypted files stay encrypted.',
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Switch(value: drive.encryptNew, onChanged: drive.setEncryptNew),
        const SizedBox(width: 4),
        TextButton(onPressed: drive.lock, child: const Text('Lock')),
      ]),
    );
  }

  void _openAddMirror() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AddMirrorPage(drive: drive)),
    );
  }

  Future<void> _replaceMirror() async {
    final ok = await _sure(
      'Replace the mirror account?',
      'Use this when the Mirror account is lost, banned or locked out. '
          'GramDrive signs out the Mirror slot. You then sign in a NEW account '
          'there, and GramDrive copies everything from the vault to it on '
          'Telegram\'s servers. Nothing is uploaded again.',
      'Continue',
    );
    if (!ok) return;
    await drive.startReplaceMirror();
    _toast('Now sign in the new account, then rebuild the mirror.');
    _openAddMirror();
  }

  Future<void> _promoteMirror() async {
    final ok = await _sure(
      'The Vault account is lost?',
      'The Mirror account takes over as the Vault, because it already holds '
          'a full copy and owns its channels. The lost account\'s slot is then '
          'wiped so you can sign in a NEW account as the mirror, and everything '
          'is copied to it.\n\nOther devices must use "Forget this drive on '
          'this device" and then "Recover my existing drive".',
      'Make the mirror the vault',
    );
    if (!ok) return;
    try {
      final result = await drive.startPromoteMirror();
      if (!mounted) return;
      if (result.lostFiles.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Some files were incomplete in the mirror'),
            content: Text(
              'These are marked unfinished. Upload them again from the '
              'originals:\n\n${result.lostFiles.take(15).join('\n')}',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
      _toast('Now sign in the new account, then rebuild the mirror.');
      _openAddMirror();
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _forgetHere() async {
    final ok = await _sure(
      'Forget this drive on this device?',
      'Removes the drive, previews and queue from THIS device only. '
          'Nothing is deleted from Telegram. Afterwards use "Recover my '
          'existing drive".',
      'Forget',
    );
    if (ok) await drive.forgetDriveOnThisDevice();
  }

  Future<void> _logOut() async {
    final ok = await _sure(
      'Log out and switch accounts?',
      'Signs both accounts out of Telegram on THIS device and clears this '
          'device\'s copy of the drive. Nothing is deleted from Telegram: '
          'your own vault is untouched and still there when you log back '
          'in.\n\nAfterwards, sign in with different Telegram accounts and '
          'use "Recover my existing drive" to see that drive instead (for '
          'example, someone else\'s GramDrive).',
      'Log out',
    );
    if (!ok) return;
    try {
      await drive.forgetDriveOnThisDevice();
      await drive.vault.wipeAndRestart();
      if (drive.mirror.step == AuthStep.ready) await drive.mirror.wipeAndRestart();
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _swap() async {
    final ok = await _sure(
      'Make the mirror the primary account?',
      'Both accounts keep every file, so nothing is copied. The accounts '
          'simply trade roles: the mirror becomes the vault and the vault '
          'becomes the mirror.\n\nOther devices must use "Forget this drive on '
          'this device" and then "Recover my existing drive".',
      'Swap',
    );
    if (!ok) return;
    try {
      await drive.swapRoles();
      _toast('Done. The mirror is now the primary account.');
    } catch (e) {
      _toast('$e');
    }
  }

  Widget _recoveryTop(BuildContext context) {
    final step = drive.state.recoveryStep;
    if (!drive.mirrorReady && step.isEmpty) {
      final ready = drive.mirror.step == AuthStep.ready;
      return Card(
        color: Theme.of(context).colorScheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Add a mirror account (recommended)',
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(ready
                  ? 'The second account is signed in. Copy everything to it now. You can stop and continue later.'
                  : 'Right now your files exist in only one account. A second account keeps its own copy, so if either account is ever lost, the other still has everything.'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: drive.rebuilding
                    ? null
                    : ready
                        ? () async => _toast(await drive.rebuildMirror())
                        : _openAddMirror,
                child: Text(drive.rebuilding
                    ? 'Copying…'
                    : ready
                        ? 'Copy everything to the mirror'
                        : 'Add a second account'),
              ),
            ],
          ),
        ),
      );
    }
    if (step.isNotEmpty) {
      final ready = drive.mirror.step == AuthStep.ready;
      return Card(
        color: Theme.of(context).colorScheme.tertiaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Replacing the mirror account',
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(ready
                  ? 'The new account is signed in. Rebuild the mirror to copy everything to it. You can stop and continue later.'
                  : 'Sign in the new account first.'),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: drive.rebuilding
                    ? null
                    : ready
                        ? () async => _toast(await drive.rebuildMirror())
                        : _openAddMirror,
                child: Text(drive.rebuilding
                    ? 'Rebuilding…'
                    : ready
                        ? 'Rebuild mirror'
                        : 'Sign in the new account'),
              ),
            ],
          ),
        ),
      );
    }
    return ExpansionTile(
      title: const Text('Accounts: swap roles or replace one'),
      children: [
        ListTile(
          title: const Text('Make the mirror the primary account'),
          subtitle: const Text('Both accounts keep working; they trade roles.'),
          trailing: OutlinedButton(
            onPressed: _swap,
            child: const Text('Swap roles'),
          ),
        ),
        ListTile(
          title: const Text('The Mirror account is lost'),
          subtitle: const Text('Sign in a new account and copy everything to it.'),
          trailing: OutlinedButton(
            onPressed: _replaceMirror,
            child: const Text('Replace mirror'),
          ),
        ),
        ListTile(
          title: const Text('The Vault account is lost'),
          subtitle: const Text('Make the mirror the vault, then add a new mirror.'),
          trailing: OutlinedButton(
            onPressed: _promoteMirror,
            child: const Text('Use the mirror'),
          ),
        ),
        ListTile(
          title: const Text('Another device changed accounts'),
          subtitle: const Text('Forget the drive here, then recover it again.'),
          trailing: OutlinedButton(
            onPressed: _forgetHere,
            child: const Text('Forget on this device'),
          ),
        ),
      ],
    );
  }

  Widget _switchAccountTile(BuildContext context) {
    return ExpansionTile(
      title: const Text('Switch to a different GramDrive'),
      children: [
        ListTile(
          title: const Text('Log out of both accounts'),
          subtitle: const Text(
              'Sign in with other accounts (yours or someone else\'s), then '
              'use "Recover my existing drive".'),
          trailing: OutlinedButton(
            onPressed: _logOut,
            child: const Text('Log out'),
          ),
        ),
      ],
    );
  }

  Widget _accountSection(BuildContext context) {
    final level = drive.hasEncryption && drive.crypto == null
        ? Protection.locked
        : drive.state.recoveryStep.isNotEmpty
            ? Protection.attention
            : drive.mirrorReady
                ? Protection.full
                : Protection.oneCopy;
    final encryption = !drive.hasEncryption
        ? 'Off'
        : drive.crypto == null
            ? 'Locked'
            : drive.encryptNew
                ? 'On for new uploads'
                : 'Set up, off for new uploads';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader('Account'),
      const SizedBox(height: 8),
      ProtectionSummary(
        level: level,
        vaultName: drive.vault.displayName ?? 'Signed in',
        mirrorName: drive.mirrorReady ? (drive.mirror.displayName ?? 'Signed in') : null,
        encryption: encryption,
        usedBytes: drive.uploadedToday,
        capBytes: drive.dailyCap,
        sizeLabel: _formatSize,
      ),
      const SizedBox(height: 8),
      _encryptionTile(context),
      const SizedBox(height: 8),
      _recoveryTop(context),
      const SizedBox(height: 8),
      _switchAccountTile(context),
    ]);
  }

  // ---- Virtual drive ---------------------------------------------------------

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
          // Watching an arbitrary folder needs a real filesystem path, which
          // Android's scoped storage does not give out. "Back up camera
          // photos and videos" below is the real equivalent there.
          if (!Platform.isAndroid)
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

  // ---- Drive maintenance ---------------------------------------------------

  Future<void> _verify() async {
    _toast('Checking every part in both channels. This can take a while.');
    try {
      final report = await drive.verifyBackups();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(report.clean
              ? 'All backups are intact'
              : 'Some copies are missing'),
          content: Text(report.summary),
          actions: [
            if (report.repairable > 0)
              TextButton(
                onPressed: () async {
                  Navigator.pop(context);
                  _toast('Copying ${report.repairable} parts to the mirror…');
                  final n = await drive.repairMirror(report);
                  _toast('Copied $n parts back to the mirror');
                },
                child: Text('Repair mirror (${report.repairable})'),
              ),
            if (report.missingVault.isNotEmpty)
              TextButton(
                onPressed: () async {
                  Navigator.pop(context);
                  final n = await drive.markVaultMissingForReupload(report);
                  _toast('$n file${n == 1 ? '' : 's'} marked for a fresh upload. '
                      'Add the same file again (or let your phone\'s auto backup '
                      'find it) and it will be stored again.');
                },
                child: Text('Mark ${report.missingVault.length} for re-upload'),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } catch (e) {
      _toast('$e');
    }
  }

  Widget _maintenanceSection(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader('Keep it healthy'),
      ActionTile(
        icon: Icons.pie_chart_outline,
        title: 'Storage overview',
        subtitle: 'What is in your drive, how safe it is, and what could be tidied.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => StoragePage(drive: drive)),
        ),
      ),
      ActionTile(
        icon: Icons.health_and_safety_outlined,
        title: 'Check my drive',
        subtitle: 'One screen that says whether your files are safe, with a '
            'fix button beside anything that is not.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => CheckupPage(drive: drive)),
        ),
      ),
      ActionTile(
        icon: Icons.restore,
        title: 'Restore test',
        subtitle: 'Get a few files back out of Telegram, from both copies, and '
            'prove they are exactly what you stored.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => RestoreTestPage(drive: drive)),
        ),
      ),
      if (!Platform.isAndroid)
        ActionTile(
          icon: Icons.save_alt,
          title: 'Save an offline copy',
          subtitle: 'Copy everything to a disk of your own, so a copy '
              'exists outside Telegram too.',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ExportPage(drive: drive, job: exportJob),
            ),
          ),
        ),
      ActionTile(
        icon: Icons.content_copy_outlined,
        title: 'Find duplicates',
        subtitle: 'Find files stored more than once, and tidy them up. '
            'Extras go to the Trash.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => DuplicatesPage(drive: drive)),
        ),
      ),
      ActionTile(
        icon: Icons.fact_check_outlined,
        title: 'Verify backups',
        subtitle: 'Check that every file is still in the vault and the '
            'mirror, and repair the mirror if copies are missing.',
        onTap: _verify,
      ),
      ActionTile(
        icon: Icons.sync,
        title: 'Sync with Telegram',
        subtitle: 'Bring this device up to date with your other devices.',
        onTap: () async => _toast(await drive.syncIndex()),
      ),
      if (drive.mirrorReady)
        ActionTile(
          icon: Icons.copy_all_outlined,
          title: 'Sync mirror',
          subtitle: 'Copy anything the mirror does not have yet.',
          onTap: drive.syncMirror,
        ),
    ]);
  }

  // ---- Danger zone -------------------------------------------------------

  Future<bool> _confirmReset() async {
    final controller = TextEditingController();
    var canReset = false;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Reset everything?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This permanently deletes every GramDrive channel in '
                'Telegram: every file, photo, video, folder and album, in '
                'both the vault and mirror accounts. There is no undo and '
                'no recovery, not even from another device.\n\n'
                'Auto-backup folders, phone backup and mounted-drive '
                'settings on this device are kept, but will re-upload '
                'everything into a brand new, empty drive.\n\n'
                'Type RESET to continue.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(border: OutlineInputBorder()),
                onChanged: (v) => setLocal(() => canReset = v.trim() == 'RESET'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton.tonalIcon(
              onPressed: canReset ? () => Navigator.pop(context, true) : null,
              icon: const Icon(Icons.delete_forever),
              label: const Text('Delete everything'),
            ),
          ],
        ),
      ),
    );
    return ok ?? false;
  }

  Future<void> _resetEverything() async {
    if (!await _confirmReset()) return;
    setState(() => _resetting = true);
    try {
      _toast(await drive.resetEverything());
    } catch (e) {
      _toast('Could not finish the reset: $e');
    } finally {
      if (mounted) setState(() => _resetting = false);
    }
  }

  Widget _dangerZoneCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader('Danger zone'),
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.error.withValues(alpha: 0.5)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.warning_amber_rounded, color: scheme.error, size: 28),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Reset everything', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text(
                'Deletes every channel GramDrive created in Telegram, in both '
                'accounts, and starts over with a fresh, empty drive. This '
                'cannot be undone.',
                style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75), height: 1.4),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                ),
                onPressed: _resetting ? null : _resetEverything,
                icon: _resetting
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: scheme.onError),
                      )
                    : const Icon(Icons.delete_forever),
                label: Text(_resetting ? 'Deleting…' : 'Reset everything'),
              ),
            ]),
          ),
        ]),
      ),
    ]);
  }
}
