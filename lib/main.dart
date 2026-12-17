import 'dart:ui' show PlatformDispatcher;
import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';

import 'background/background_uploads.dart';
import 'crypto/crypto_vault.dart';
import 'drive/drive_controller.dart';
import 'drive/drive_state.dart';
import 'drive/index_codec.dart';
import 'dav/drive_service.dart';
import 'drive/auto_backup.dart';
import 'drive/phone_backup.dart';
import 'import/importer.dart';
import 'package:country_picker/country_picker.dart';

import 'dav/dav_server.dart';
import 'platform/desktop_shell.dart';
import 'platform/device_conditions.dart';
import 'platform/app_log.dart';
import 'platform/notifier.dart';
import 'telegram/proxy_service.dart';
import 'ui/auth/onboarding.dart';
import 'ui/checkup_page.dart';
import 'ui/duplicates_page.dart';
import 'ui/storage_page.dart';
import 'platform/health_scheduler.dart';
import 'ui/export_page.dart';
import 'export/export_job.dart';
import 'ui/restore_test_page.dart';
import 'ui/browser.dart';
import 'ui/photos_page.dart';
import 'ui/sections.dart';
import 'ui/transfers.dart';
import 'ui/settings.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';
import 'telegram/account.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Anything that goes wrong without being caught is written to the log.
  FlutterError.onError = (d) => AppLog.write('${d.exceptionAsString()}\n${d.stack}', level: 'error');
  PlatformDispatcher.instance.onError = (error, stack) {
    AppLog.write('$error\n$stack', level: 'error');
    return true;
  };
  AppLog.write('GramDrive started');
  MediaKit.ensureInitialized();
  await Notifier.init();
  runApp(const GramDriveApp());
}

class GramDriveApp extends StatelessWidget {
  const GramDriveApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GramDrive',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(Brightness.light),
      darkTheme: AppTheme.build(Brightness.dark),
      themeMode: ThemeMode.system,
      supportedLocales: const [Locale('en')],
      localizationsDelegates: const [CountryLocalizations.delegate],
      home: const AccountsPage(),
    );
  }
}

class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key});

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  final accounts = [
    AccountController(id: 'vault', label: 'Vault account'),
    AccountController(
      id: 'mirror',
      label: 'Mirror account (optional, recommended)',
    )..note = 'Optional but recommended: a second account keeps a second '
        'copy of everything. You can add it any time.',
  ];
  late final drive = DriveController(vault: accounts[0], mirror: accounts[1]);
  late final autoBackup = AutoBackup(drive);
  late final phoneBackup = PhoneBackup(drive);
  late final importJob = ImportJob(drive);
  late final health = HealthScheduler(drive);
  late final service = DriveService(drive);
  late final shellIntegration = DesktopShell(drive);
  bool _dragging = false;
  bool _onboarding = true;
  bool _driveLoading = false;

  /// The drive's saved state is read as soon as both accounts are signed in,
  /// whichever tab is showing.
  bool _synced = false;

  void _loadWhenReady() {
    // Once the primary account is signed in, bring the drive up to date.
    if (_driveLoading && !_synced && drive.vault.step == AuthStep.ready) {
      _synced = true;
      drive.syncIndex();
    }
    if (_driveLoading) return;
    if (accounts.any((a) => a.step == AuthStep.ready)) {
      _driveLoading = true;
      drive.load().then((_) async {
        await drive.loadPolicy();
        unawaited(shellIntegration.start());
        await autoBackup.load();
        autoBackup.start();
        await phoneBackup.load();
        phoneBackup.start();
        health.start();
        await service.resume();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    BackgroundUploads.init();
    drive.conditionsProvider = readDeviceConditions;
    drive.streamTicket = _streamTicket;
    drive.onRunFinished = _announceRun;
    for (final a in accounts) {
      a.addListener(_loadWhenReady);
    }
    drive.onActivity = (active, text) {
      if (active) {
        BackgroundUploads.show(text);
      } else {
        BackgroundUploads.stop();
      }
    };
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => BackgroundUploads.requestPermissions(),
    );
    // Start one after the other so the two logins never race.
    () async {
      for (final account in accounts) {
        await account.start();
      }
      await ProxyService.applyStored(accounts);
    }();
  }

  /// Lets the video player read a file through the local server while it
  /// is still being downloaded from Telegram.
  Future<StreamTicket?> _streamTicket(DriveEntry e) async {
    await service.start();
    final folder = DriveController.cleanPath(e.folder);
    final segments = [if (folder.isNotEmpty) ...folder.split('/'), e.name];
    final url = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: service.port,
      pathSegments: segments,
    ).toString();
    final login = base64.encode(utf8.encode('${DavServer.user}:${service.token}'));
    return StreamTicket(url, {'Authorization': 'Basic $login'});
  }

  void _announceRun(int stored, int failed, String held) {
    if (drive.state.ui['notify'] == 'false') return;
    if (failed > 0) {
      Notifier.show(
        'Some files did not upload',
        '$failed failed${stored > 0 ? ', $stored stored' : ''}. Open GramDrive to try again.',
      );
    } else if (stored > 0) {
      Notifier.show(
        'Upload finished',
        '$stored file${stored == 1 ? ' is' : 's are'} safe in your drive'
            '${held.isEmpty ? '.' : '. The rest is waiting: $held'}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tabs = AppShell(
      drive: drive,
      destinations: const [
        ShellDestination('Photos', Icons.photo_outlined, Icons.photo),
        ShellDestination('Files', Icons.folder_outlined, Icons.folder),
        ShellDestination('Upload', Icons.cloud_upload_outlined, Icons.cloud_upload),
        ShellDestination('Settings', Icons.tune_outlined, Icons.tune),
      ],
      pages: [
        PhotosPage(drive: drive),
        DriveBrowser(drive: drive, accounts: accounts),
        ListenableBuilder(
          listenable: Listenable.merge(accounts),
          builder: (context, _) => Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 120),
                children: [
                  const PageHeader(
                    'Upload and accounts',
                    subtitle: 'What is stored, how safe it is, and what is sending.',
                  ),
                  DrivePanel(drive: drive, accounts: accounts),
                ],
              ),
            ),
          ),
        ),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: SettingsPage(
                drive: drive,
                service: service,
                autoBackup: autoBackup,
                phoneBackup: phoneBackup,
                importJob: importJob,
                accounts: accounts),
          ),
        ),
      ],
    );
    final shell = (Platform.isWindows || Platform.isMacOS || Platform.isLinux)
        ? _withDrop(context, tabs)
        : tabs;
    // The setup flow takes over on first run, and whenever the main account
    // is signed out, on every platform. The app proper is built once and
    // reused, so the flow's updates do not rebuild it.
    return ListenableBuilder(
      listenable: Listenable.merge([drive, ...accounts]),
      builder: (context, _) {
        const signedOut = {
          AuthStep.needPhone,
          AuthStep.needCode,
          AuthStep.needPassword,
          AuthStep.needQr,
        };
        if (_onboarding || signedOut.contains(drive.vault.step)) {
          return Onboarding(
            drive: drive,
            onFinished: () => setState(() => _onboarding = false),
          );
        }
        return shell;
      },
    );
  }

  Widget _withDrop(BuildContext context, Widget tabs) {
    // Files and folders can be dropped anywhere in the window.
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) async {
        setState(() => _dragging = false);
        if (!drive.isSetUp) return;
        final before = drive.queue.length;
        final files = <String>[];
        for (final f in details.files) {
          if (FileSystemEntity.isDirectorySync(f.path)) {
            await drive.addFolder(f.path, into: drive.browsingFolder);
          } else {
            files.add(f.path);
          }
        }
        if (files.isNotEmpty) {
          await drive.addFiles(files, into: drive.browsingFolder);
        }
        if (context.mounted) {
          announceQueued(context, drive, drive.queue.length - before);
        }
      },
      child: Stack(children: [
        tabs,
        if (_dragging)
          Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(
                color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.15),
                child: Center(
                  child: Text(
                    drive.browsingFolder.isEmpty
                        ? 'Drop to upload'
                        : 'Drop to upload to ${drive.browsingFolder}',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

String _size(int bytes) {
  const gb = 1024 * 1024 * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class DrivePanel extends StatefulWidget {
  const DrivePanel({super.key, required this.drive, required this.accounts});
  final DriveController drive;
  final List<AccountController> accounts;

  @override
  State<DrivePanel> createState() => _DrivePanelState();
}

class _DrivePanelState extends State<DrivePanel> {
  bool _loading = false;
  late final exportJob = ExportJob(widget.drive);

  DriveController get d => widget.drive;

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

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

  Future<void> _setUpEncryption() async {
    final first = await _ask('Choose a passphrase',
        'At least 10 characters. There is no way to reset it.');
    if (first == null) return;
    if (first.length < 10) return _toast('Use at least 10 characters');
    final second = await _ask('Repeat the passphrase', 'Passphrase');
    if (second != first) return _toast('The passphrases did not match');
    _toast('Creating keys…');
    final recovery = await d.setUpEncryption(first);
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
              d.setUi('recoveryKeySaved', 'true');
              Navigator.pop(context);
            },
            child: const Text('I have saved it'),
          ),
        ],
      ),
    );
  }

  Future<void> _verify() async {
    _toast('Checking every part in both channels. This can take a while.');
    try {
      final report = await d.verifyBackups();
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
                  final n = await d.repairMirror(report);
                  _toast('Copied $n parts back to the mirror');
                },
                child: Text('Repair mirror (${report.repairable})'),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (e) {
      _toast('$e');
    }
  }

  /// New device: find the drive in Telegram and rebuild it. If the index is
  /// encrypted, ask for the passphrase or recovery key and try again.
  Future<void> _recover() async {
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        await d.recoverDrive();
        _toast('Your drive was recovered');
        return;
      } on NeedsUnlock {
        final secret = await _ask(
          'Unlock encryption',
          'Passphrase or recovery key',
        );
        if (secret == null) return;
        final digits = secret.replaceAll(RegExp(r'[\s-]'), '');
        final isRecoveryKey = digits.length == 64 && secret.contains('-');
        try {
          await d.unlock(secret, recoveryKey: isRecoveryKey);
        } on WrongPassphrase {
          _toast('That did not work. Check it and try again.');
        }
      } catch (e) {
        _toast('$e');
        return;
      }
    }
  }

  Future<void> _unlock({bool recovery = false}) async {
    final secret = await _ask(
      recovery ? 'Recovery key' : 'Unlock encryption',
      recovery ? 'Recovery key' : 'Passphrase',
      secret: !recovery,
    );
    if (secret == null) return;
    try {
      await d.unlock(secret, recoveryKey: recovery);
    } on WrongPassphrase {
      _toast('That did not work. Check it and try again.');
    }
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
    await d.startReplaceMirror();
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
      final result = await d.startPromoteMirror();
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
    if (ok) await d.forgetDriveOnThisDevice();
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
      await d.swapRoles();
      _toast('Done. The mirror is now the primary account.');
    } catch (e) {
      _toast('$e');
    }
  }

  void _openAddMirror() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AddMirrorPage(drive: d)),
    );
  }

  Widget _recoverySection(BuildContext context) {
    final step = d.state.recoveryStep;
    if (!d.mirrorReady && step.isEmpty) {
      final ready = d.mirror.step == AuthStep.ready;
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
                onPressed: d.rebuilding
                    ? null
                    : ready
                        ? () async => _toast(await d.rebuildMirror())
                        : _openAddMirror,
                child: Text(d.rebuilding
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
      final ready = d.mirror.step == AuthStep.ready;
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
                onPressed: d.rebuilding
                    ? null
                    : ready
                        ? () async => _toast(await d.rebuildMirror())
                        : _openAddMirror,
                child: Text(d.rebuilding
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

  Widget _encryptionTile(BuildContext context) {
    if (!d.hasEncryption) {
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
    if (d.crypto == null) {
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
      subtitle: d.encryptNew
          ? 'On. Files are sealed before they leave this device.'
          : 'Off for new uploads. Existing encrypted files stay encrypted.',
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Switch(value: d.encryptNew, onChanged: d.setEncryptNew),
        const SizedBox(width: 4),
        TextButton(onPressed: d.lock, child: const Text('Lock')),
      ]),
    );
  }

  String _statusWord(UploadItem i) {
    if (i.detail.isNotEmpty && i.status != ItemStatus.done) return i.detail;
    return switch (i.status) {
      ItemStatus.queued => 'Waiting',
      ItemStatus.hashing => 'Checking',
      ItemStatus.uploading => 'Uploading',
      ItemStatus.mirroring => 'Copying to the mirror',
      ItemStatus.done => i.detail.isEmpty ? 'Done' : i.detail,
      ItemStatus.paused => 'Paused',
      ItemStatus.failed => 'Failed',
    };
  }

  Widget _firstRun(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader('Set up your drive'),
      const SizedBox(height: 8),
      const Text('Your drive keeps your files in private channels of your own '
          'Telegram account. You can add a second account later for a second copy.'),
      if (d.status.isNotEmpty && d.status != 'Not set up yet')
        Padding(padding: const EdgeInsets.only(top: 8), child: Text(d.status)),
      const SizedBox(height: 16),
      Wrap(spacing: 12, runSpacing: 12, children: [
        FilledButton.icon(
          onPressed: d.settingUp ? null : d.setUp,
          icon: const Icon(Icons.add_circle_outline),
          label: Text(d.settingUp ? 'Setting up…' : 'Set up my drive'),
        ),
        OutlinedButton.icon(
          onPressed: d.settingUp ? null : _recover,
          icon: const Icon(Icons.cloud_download_outlined),
          label: const Text('Recover my existing drive'),
        ),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([d, ...widget.accounts]),
      builder: (context, _) {
        final ready = d.vault.step == AuthStep.ready;
        if (!ready) return const SizedBox.shrink();
        if (!_loading) {
          _loading = true;
          d.load();
        }
        if (!d.isSetUp) return _firstRun(context);

        final level = d.hasEncryption && d.crypto == null
            ? Protection.locked
            : d.state.recoveryStep.isNotEmpty
                ? Protection.attention
                : d.mirrorReady
                    ? Protection.full
                    : Protection.oneCopy;
        final encryption = !d.hasEncryption
            ? 'Off'
            : d.crypto == null
                ? 'Locked'
                : d.encryptNew
                    ? 'On for new uploads'
                    : 'Set up, off for new uploads';
        final waiting = d.queue.where((i) => i.status != ItemStatus.done).length;
        final scheme = Theme.of(context).colorScheme;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ProtectionSummary(
              level: level,
              vaultName: d.vault.displayName ?? 'Signed in',
              mirrorName: d.mirrorReady ? (d.mirror.displayName ?? 'Signed in') : null,
              encryption: encryption,
              usedBytes: d.uploadedToday,
              capBytes: d.dailyCap,
              sizeLabel: _size,
            ),

            // ---- Upload ----------------------------------------------------
            SectionHeader(
              'Upload',
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (d.queue.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => showTransfers(context, d),
                    icon: const Icon(Icons.analytics_outlined, size: 18),
                    label: const Text('Details'),
                  ),
                if (waiting > 0)
                  d.running
                      ? TextButton.icon(
                          onPressed: d.pause,
                          icon: const Icon(Icons.pause),
                          label: const Text('Pause'),
                        )
                      : TextButton.icon(
                          onPressed: d.run,
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Resume'),
                        ),
                if (d.queue.any((i) => i.status == ItemStatus.done))
                  TextButton(
                    onPressed: d.clearFinished,
                    child: const Text('Clear finished'),
                  ),
              ]),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 12, children: [
              FilledButton.icon(
                onPressed: () async {
                  final r = await FilePicker.pickFiles();
                  final paths = [
                    for (final f in r) if (f.path != null) f.path!
                  ];
                  if (paths.isNotEmpty) {
                    await d.addFiles(paths);
                    if (context.mounted) announceQueued(context, d, paths.length);
                  }
                },
                icon: const Icon(Icons.upload_file),
                label: const Text('Add files'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final dir = await FilePicker.getDirectoryPath();
                  if (dir == null) return;
                  final before = d.queue.length;
                  await d.addFolder(dir);
                  if (context.mounted) {
                    announceQueued(context, d, d.queue.length - before);
                  }
                },
                icon: const Icon(Icons.drive_folder_upload),
                label: const Text('Add a folder'),
              ),
            ]),
            const SizedBox(height: 8),
            if (d.queue.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  'Nothing is waiting. Add files here, drop them anywhere in '
                  'the window, or set up auto-backup in Settings.',
                  style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.7)),
                ),
              )
            else
              for (final item in d.queue)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: Icon(
                    item.status == ItemStatus.failed
                        ? Icons.error_outline
                        : item.status == ItemStatus.done
                            ? Icons.check_circle_outline
                            : Icons.insert_drive_file_outlined,
                    color: item.status == ItemStatus.failed ? scheme.error : null,
                  ),
                  title: Text(item.name, overflow: TextOverflow.ellipsis),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${_size(item.size)} · ${_statusWord(item)}'),
                      if (item.status == ItemStatus.uploading ||
                          item.status == ItemStatus.mirroring)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: LinearProgressIndicator(
                            value: item.progress > 0 ? item.progress : null,
                          ),
                        ),
                    ],
                  ),
                  trailing: item.status == ItemStatus.done
                      ? null
                      : IconButton(
                          tooltip: 'Remove from the queue',
                          icon: const Icon(Icons.close),
                          onPressed: () => d.cancelItem(item),
                        ),
                ),

            // ---- Protection ------------------------------------------------
            const SectionHeader('Protection'),
            _encryptionTile(context),
            const SizedBox(height: 8),
            _recoverySection(context),

            // ---- Maintenance -----------------------------------------------
            const SectionHeader('Keep it healthy'),
            ActionTile(
              icon: Icons.pie_chart_outline,
              title: 'Storage overview',
              subtitle: 'What is in your drive, how safe it is, and what could be tidied.',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => StoragePage(drive: d)),
              ),
            ),
            ActionTile(
              icon: Icons.health_and_safety_outlined,
              title: 'Check my drive',
              subtitle: 'One screen that says whether your files are safe, with a '
                  'fix button beside anything that is not.',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => CheckupPage(drive: d)),
              ),
            ),
            ActionTile(
              icon: Icons.restore,
              title: 'Restore test',
              subtitle: 'Get a few files back out of Telegram, from both copies, and '
                  'prove they are exactly what you stored.',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => RestoreTestPage(drive: d)),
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
                    builder: (_) => ExportPage(drive: d, job: exportJob),
                  ),
                ),
              ),
            ActionTile(
              icon: Icons.content_copy_outlined,
              title: 'Find duplicates',
              subtitle: 'Find files stored more than once, and tidy them up. '
                  'Extras go to the Trash.',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => DuplicatesPage(drive: d)),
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
              onTap: () async => _toast(await d.syncIndex()),
            ),
            if (d.mirrorReady)
              ActionTile(
                icon: Icons.copy_all_outlined,
                title: 'Sync mirror',
                subtitle: 'Copy anything the mirror does not have yet.',
                onTap: d.syncMirror,
              ),
          ],
        );
      },
    );
  }
}
