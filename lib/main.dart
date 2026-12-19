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
import 'background/share_intent.dart';
import 'platform/android_folder_import.dart';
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
import 'platform/health_scheduler.dart';
import 'ui/browser.dart';
import 'ui/import_page.dart';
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
      builder: (context, child) => Focus(
        autofocus: true,
        // A page can still act on Escape itself (closing a preview, say)
        // before this ever sees it; this is only the last-resort catch so
        // a stray Escape never reaches the window and minimises it.
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child!,
      ),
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
  late final shareIntent = ShareIntent(drive);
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
    shareIntent.start();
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
                  if (!Platform.isAndroid)
                    ListenableBuilder(
                      listenable: importJob,
                      builder: (context, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SectionHeader('Import'),
                          ActionTile(
                            icon: Icons.move_down_outlined,
                            title: 'Import from Google Photos, OneDrive or a folder',
                            subtitle: importJob.busy
                                ? 'Importing: ${importJob.stored} of ${importJob.total} stored'
                                : 'Keeps real dates, albums and stars. Slow and careful on purpose.',
                            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                              builder: (_) => ImportPage(drive: drive, job: importJob),
                            )),
                          ),
                        ],
                      ),
                    ),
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

        final waiting = d.queue.where((i) => i.status != ItemStatus.done).length;
        final scheme = Theme.of(context).colorScheme;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
                  // Android cannot read an arbitrary folder's real path
                  // (scoped storage), so it is picked and copied through
                  // the Storage Access Framework instead.
                  final dir = AndroidFolderImport.supported
                      ? await AndroidFolderImport.pickFolderToLocalCache()
                      : await FilePicker.getDirectoryPath();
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
          ],
        );
      },
    );
  }
}
