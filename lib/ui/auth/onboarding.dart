import 'dart:async';

import 'package:animations/animations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import '../../background/background_uploads.dart';
import '../../crypto/crypto_vault.dart';
import '../../drive/drive_controller.dart';
import '../../drive/index_codec.dart';
import '../../telegram/account.dart';
import '../theme.dart';
import 'sign_in_flow.dart';

/// Why a second account matters, in plain words. Used on first run and on
/// the page that adds it later.
class MirrorWhy extends StatelessWidget {
  const MirrorWhy({super.key, this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget point(IconData icon, String title, String body) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 22, color: scheme.primary),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(body,
                    style: TextStyle(
                        height: 1.4, color: scheme.onSurface.withValues(alpha: 0.75))),
              ]),
            ),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      point(
        Icons.gpp_maybe_outlined,
        'Any account can be lost',
        'Telegram can lock or ban an account without warning, and everything '
            'that account owns is deleted with it.',
      ),
      point(
        Icons.copy_all_outlined,
        'A second account keeps its own copy',
        'Every file is copied to it inside Telegram. Nothing is uploaded twice, '
            'so it costs no extra data.',
      ),
      point(
        Icons.swap_horiz,
        'Either one can take over',
        'If one account is lost, the other still has everything, and you can '
            'add a new one in a few taps.',
      ),
      if (!compact)
        point(
          Icons.tips_and_updates_outlined,
          'A tip',
          'Use a different phone number, and do not switch between the two '
              'accounts inside the Telegram app. That keeps them apart.',
        ),
    ]);
  }
}

Widget _logoBadge(BuildContext context, {double size = 64}) {
  final scheme = Theme.of(context).colorScheme;
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: scheme.primary.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(size * 0.3),
    ),
    child: Icon(Icons.cloud_done_outlined, size: size * 0.5, color: scheme.primary),
  );
}

/// A page that lets a second account sign in later, from the Upload tab.
class AddMirrorPage extends StatefulWidget {
  const AddMirrorPage({super.key, required this.drive});
  final DriveController drive;

  @override
  State<AddMirrorPage> createState() => _AddMirrorPageState();
}

class _AddMirrorPageState extends State<AddMirrorPage> {
  bool _showWhy = true;

  @override
  Widget build(BuildContext context) {
    final d = widget.drive;
    return Scaffold(
      appBar: AppBar(title: const Text('Add a second account')),
      body: ListenableBuilder(
        listenable: Listenable.merge([d, d.mirror]),
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.only(bottom: 48),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                    child: ExpansionTile(
                      initiallyExpanded: _showWhy,
                      onExpansionChanged: (v) => _showWhy = v,
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Why add a second account?'),
                      children: const [MirrorWhy(compact: true)],
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: 560,
                child: SignInFlow(
                  account: d.mirror,
                  title: 'Sign in your second account',
                  subtitle:
                      'Use a different number from your main account. It only keeps a copy.',
                  onSignedIn: () {
                    Navigator.of(context).pop();
                    d.rebuildMirror();
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Everything before the app proper: a welcome, signing in, making or
/// recovering the drive, and the optional second account. It owns the whole
/// sequence so each step can animate into the next.
class Onboarding extends StatefulWidget {
  const Onboarding({super.key, required this.drive, required this.onFinished});
  final DriveController drive;
  final VoidCallback onFinished;

  @override
  State<Onboarding> createState() => _OnboardingState();
}

enum _MirrorPhase { intro, signIn, copying }

class _OnboardingState extends State<Onboarding> {
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(accountName: 'gramdrive', usesDataProtectionKeychain: false),
  );
  bool? _welcomedBefore; // null while we look
  bool? _permsAskedBefore; // null while we look; only matters on Android
  bool _welcomed = false;
  bool _wantsRecover = false;
  bool _sawSignIn = false;
  bool _vaultDone = false;
  bool _finishing = false;
  bool _recovering = false;
  String? _recoverError;
  _MirrorPhase _mirror = _MirrorPhase.intro;

  DriveController get d => widget.drive;

  @override
  void initState() {
    super.initState();
    Future.wait([
      _storage.read(key: 'welcomed'),
      _storage.read(key: 'permsAsked'),
    ]).then((v) {
      if (mounted) {
        setState(() {
          _welcomedBefore = v[0] == 'yes';
          _permsAskedBefore = v[1] == 'yes';
        });
      }
    });
  }

  bool get _starting =>
      [d.vault, d.mirror].any((a) => a.step == AuthStep.starting && a.error == null);

  bool get _mirrorPending =>
      d.state.ui['mirrorStep'] == 'pending' && !d.mirrorReady;

  /// 1 sign in, 2 the drive, 3 the second account.
  int get _dot {
    if (d.vault.step != AuthStep.ready || (_sawSignIn && !_vaultDone)) return 1;
    if (!d.isSetUp) return 2;
    return 3;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([d, d.vault, d.mirror]),
      builder: (context, _) {
        final page = _page(context);
        return Scaffold(
          body: SafeArea(
            child: Column(children: [
              _topBar(context),
              Expanded(
                child: PageTransitionSwitcher(
                  duration: reduceMotion(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 350),
                  transitionBuilder: (child, animation, secondary) =>
                      SharedAxisTransition(
                    animation: animation,
                    secondaryAnimation: secondary,
                    transitionType: SharedAxisTransitionType.horizontal,
                    fillColor: Colors.transparent,
                    child: child,
                  ),
                  child: page,
                ),
              ),
            ]),
          ),
        );
      },
    );
  }

  Widget _topBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final show = _welcomed || _welcomedBefore == true;
    if (!show) return const SizedBox(height: 16);
    final labels = ['Sign in', 'Your drive', 'Second account'];
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        for (var i = 0; i < labels.length; i++) ...[
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i + 1 < _dot
                  ? scheme.primary
                  : i + 1 == _dot
                      ? scheme.primary.withValues(alpha: 0.16)
                      : Colors.transparent,
              border: Border.all(
                color: i + 1 <= _dot ? scheme.primary : scheme.outlineVariant,
                width: 2,
              ),
            ),
            child: i + 1 < _dot
                ? Icon(Icons.check, size: 16, color: scheme.onPrimary)
                : Text('${i + 1}',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: i + 1 == _dot ? scheme.primary : scheme.outline)),
          ),
          if (MediaQuery.sizeOf(context).width > 520) ...[
            const SizedBox(width: 8),
            Text(labels[i],
                style: TextStyle(
                    fontWeight: i + 1 == _dot ? FontWeight.w600 : FontWeight.w400,
                    color: i + 1 == _dot ? scheme.onSurface : scheme.outline)),
          ],
          if (i < labels.length - 1)
            Container(
              width: 28,
              height: 2,
              margin: const EdgeInsets.symmetric(horizontal: 10),
              color: i + 1 < _dot ? scheme.primary : scheme.outlineVariant,
            ),
        ],
      ]),
    );
  }

  Widget _page(BuildContext context) {
    // Looking at what is stored, or at Telegram starting up.
    if (_welcomedBefore == null || _permsAskedBefore == null || _starting) {
      return const _Splash(key: ValueKey('splash'));
    }

    final vaultReady = d.vault.step == AuthStep.ready;
    if (!vaultReady) {
      if (!_welcomed && _welcomedBefore != true) {
        return _welcome(context);
      }
      _sawSignIn = true;
      return _signIn(context);
    }
    if (_sawSignIn && !_vaultDone) return _signIn(context);

    if (!d.loaded) return const _Splash(key: ValueKey('loading'));
    if (!d.isSetUp) return _drive(context);
    if (_mirrorPending) return _mirrorStep(context);
    if (BackgroundUploads.supported && _permsAskedBefore != true) {
      return _permissionsStep(context);
    }

    if (!_finishing) {
      _finishing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onFinished();
      });
    }
    return const _Splash(key: ValueKey('finishing'));
  }

  // ---- Welcome ---------------------------------------------------------------

  Future<void> _start({bool recover = false}) async {
    await _storage.write(key: 'welcomed', value: 'yes');
    if (!mounted) return;
    setState(() {
      _welcomed = true;
      _wantsRecover = recover;
    });
  }

  Widget _welcome(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget row(IconData icon, String title, String body) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, color: scheme.primary),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(body,
                    style: TextStyle(
                        height: 1.4, color: scheme.onSurface.withValues(alpha: 0.75))),
              ]),
            ),
          ]),
        );
    return Center(
      key: const ValueKey('welcome'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(children: [
            reduceMotion(context)
                ? _logoBadge(context, size: 84)
                : _logoBadge(context, size: 84)
                    .animate()
                    .scale(duration: 450.ms, curve: Curves.easeOutBack),
            const SizedBox(height: 24),
            Text('Your files, safe in your own Telegram',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 28),
            row(Icons.visibility_off_outlined, 'Private',
                'Files live in channels only you can see.'),
            row(Icons.lock_outline, 'Encrypted if you want',
                'Sealed on this device before anything is sent.'),
            row(Icons.copy_all_outlined, 'Two copies',
                'Add a second account and every file is stored twice.'),
            const SizedBox(height: 28),
            SizedBox(
              width: double.infinity,
              height: 54,
              child: FilledButton(
                onPressed: () => _start(),
                child: const Text('Get started'),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => _start(recover: true),
              child: const Text('I already have a GramDrive'),
            ),
          ]),
        ),
      ),
    );
  }

  // ---- Sign in ---------------------------------------------------------------

  Widget _signIn(BuildContext context) {
    return SignInFlow(
      key: const ValueKey('signin'),
      account: d.vault,
      title: 'Sign in to Telegram',
      subtitle: 'This account holds your files. You can add a second one in a moment.',
      onSignedIn: () {
        if (mounted) setState(() => _vaultDone = true);
      },
    );
  }

  // ---- The drive ---------------------------------------------------------------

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

  Future<void> _create() async {
    await d.setUp();
    if (d.isSetUp) d.setUi('mirrorStep', 'pending');
  }

  Future<void> _recover() async {
    setState(() {
      _recovering = true;
      _recoverError = null;
    });
    try {
      for (var attempt = 0; attempt < 4; attempt++) {
        try {
          await d.recoverDrive();
          if (!d.mirrorReady) d.setUi('mirrorStep', 'pending');
          return;
        } on NeedsUnlock {
          final secret =
              await _ask('Unlock encryption', 'Passphrase or recovery key');
          if (secret == null) return;
          final digits = secret.replaceAll(RegExp(r'[\s-]'), '');
          final isRecoveryKey = digits.length == 64 && secret.contains('-');
          try {
            await d.unlock(secret, recoveryKey: isRecoveryKey);
          } on WrongPassphrase {
            _recoverError = 'That did not work. Check it and try again.';
          }
        }
      }
    } catch (e) {
      _recoverError = '$e';
    } finally {
      if (mounted) setState(() => _recovering = false);
    }
  }

  Widget _drive(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final working = d.settingUp || _recovering;
    final create = FilledButton(
      onPressed: working ? null : _create,
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
      child: Text(d.settingUp ? 'Creating your drive…' : 'Create my drive'),
    );
    final recover = OutlinedButton(
      onPressed: working ? null : _recover,
      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(54)),
      child: Text(_recovering ? 'Looking for your drive…' : 'I already have a drive'),
    );
    return Center(
      key: const ValueKey('drive'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(children: [
            _logoBadge(context, size: 72),
            const SizedBox(height: 20),
            Text(_wantsRecover ? 'Find your drive' : 'Create your drive',
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(
              _wantsRecover
                  ? 'GramDrive looks for the private channel it made in this account and brings everything back.'
                  : 'GramDrive makes a private channel in your Telegram account to hold your files. Nobody else can see it.',
              textAlign: TextAlign.center,
              style: TextStyle(height: 1.45, color: scheme.onSurface.withValues(alpha: 0.75)),
            ),
            const SizedBox(height: 28),
            if (_wantsRecover) ...[recover, const SizedBox(height: 12), create]
            else ...[create, const SizedBox(height: 12), recover],
            if (working) ...[
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: const LinearProgressIndicator(minHeight: 3),
              ),
              const SizedBox(height: 8),
              Text(d.status, style: Theme.of(context).textTheme.bodySmall),
            ],
            if (!working && d.status.startsWith('Setup failed') || _recoverError != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(_recoverError ?? d.status,
                    style: TextStyle(color: scheme.error), textAlign: TextAlign.center),
              ),
          ]),
        ),
      ),
    );
  }

  // ---- The second account ----------------------------------------------------------

  void _skipMirror() => d.setUi('mirrorStep', 'done');

  Widget _mirrorStep(BuildContext context) {
    switch (_mirror) {
      case _MirrorPhase.intro:
        return Center(
          key: const ValueKey('mirror-intro'),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.14),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.copy_all_outlined,
                      size: 34, color: Theme.of(context).colorScheme.primary),
                ),
                const SizedBox(height: 20),
                Text('Add a second account',
                    style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 4),
                Text('Optional, but recommended',
                    style: TextStyle(color: Theme.of(context).colorScheme.primary)),
                const SizedBox(height: 20),
                const MirrorWhy(),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: () => setState(() => _mirror = _MirrorPhase.signIn),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
                  child: const Text('Add a second account'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _skipMirror,
                  child: const Text('Maybe later'),
                ),
                Text(
                  'You can add it any time from the Upload tab.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ]),
            ),
          ),
        );
      case _MirrorPhase.signIn:
        return SignInFlow(
          key: const ValueKey('mirror-signin'),
          account: d.mirror,
          title: 'Sign in your second account',
          subtitle: 'Use a different number from your main account. It only keeps a copy.',
          onSignedIn: () async {
            setState(() => _mirror = _MirrorPhase.copying);
            await d.rebuildMirror();
            d.setUi('mirrorStep', 'done');
          },
        );
      case _MirrorPhase.copying:
        return Center(
          key: const ValueKey('mirror-copying'),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 20),
            Text('Setting up your second copy…',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(d.status, style: Theme.of(context).textTheme.bodySmall),
          ]),
        );
    }
  }

  // ---- Permissions (Android only) --------------------------------------------

  Future<void> _choosePermissions(bool allow) async {
    if (allow) await BackgroundUploads.requestPermissions();
    await _storage.write(key: 'permsAsked', value: 'yes');
    if (mounted) setState(() => _permsAskedBefore = true);
  }

  Widget _permissionsStep(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget row(IconData icon, String title, String body) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, color: scheme.primary),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(body,
                    style: TextStyle(
                        height: 1.4, color: scheme.onSurface.withValues(alpha: 0.75))),
              ]),
            ),
          ]),
        );
    return Center(
      key: const ValueKey('perms'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(children: [
            _logoBadge(context, size: 72),
            const SizedBox(height: 20),
            Text('Keep backups running', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(
              'Two quick permissions keep an upload going after you lock the '
              'screen or switch apps.',
              textAlign: TextAlign.center,
              style: TextStyle(height: 1.45, color: scheme.onSurface.withValues(alpha: 0.75)),
            ),
            const SizedBox(height: 20),
            row(Icons.notifications_outlined, 'Notifications',
                'Shows a quiet notification while GramDrive is uploading in the background.'),
            row(Icons.battery_charging_full_outlined, 'Skip battery optimization',
                'Otherwise Android can pause a long upload after a few minutes.'),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              height: 54,
              child: FilledButton(
                onPressed: () => _choosePermissions(true),
                child: const Text('Allow'),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => _choosePermissions(false),
              child: const Text('Not now'),
            ),
          ]),
        ),
      ),
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _logoBadge(context, size: 72),
        const SizedBox(height: 24),
        const SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(strokeWidth: 3),
        ),
      ]),
    );
  }
}
