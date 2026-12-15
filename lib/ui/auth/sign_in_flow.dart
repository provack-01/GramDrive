import 'dart:async';
import 'dart:io';

import 'package:animations/animations.dart';
import 'package:country_picker/country_picker.dart';
import 'package:flutter/material.dart' as m show Icon, Icons, InputDecoration;
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../telegram/account.dart';
import '../theme.dart';

/// Turns Telegram's error words into sentences a person can act on.
String friendlyAuthError(String raw, {int waitSeconds = 0}) {
  final r = raw.toUpperCase();
  if (r.contains('PHONE_NUMBER_INVALID')) {
    return 'That number does not look right. Check the country and the digits.';
  }
  if (r.contains('PHONE_NUMBER_BANNED')) {
    return 'Telegram does not allow this number to sign in.';
  }
  if (r.contains('PHONE_CODE_INVALID') || r.contains('CODE_INVALID')) {
    return 'That code is not right. Try again.';
  }
  if (r.contains('PHONE_CODE_EXPIRED') || r.contains('CODE_EXPIRED')) {
    return 'That code has expired. Ask for a new one.';
  }
  if (r.contains('PASSWORD_HASH_INVALID') || r.contains('PASSWORD')) {
    return 'That password is not right.';
  }
  if (r.contains('TOO MANY') || r.contains('FLOOD') || waitSeconds > 0) {
    return 'Telegram asked you to slow down. This protects your account. '
        'Try again in ${waitSeconds > 0 ? '$waitSeconds seconds' : 'a minute'}.';
  }
  if (r.contains('NETWORK') || r.contains('CONNECTION') || r.contains('TIMEOUT')) {
    return 'Cannot reach Telegram. Check your internet and try again.';
  }
  return raw;
}

enum _Stage { connecting, phone, code, password, qr, done, problem }

/// Signing in to Telegram, one calm screen at a time: number, code, password.
/// Every wait shows progress, nothing you typed disappears, and the code
/// boxes submit by themselves when you finish typing.
class SignInFlow extends StatefulWidget {
  const SignInFlow({
    super.key,
    required this.account,
    this.onSignedIn,
    this.title = 'Sign in to Telegram',
    this.subtitle = 'Enter the phone number of your Telegram account.',
  });

  final AccountController account;

  /// Called a moment after sign-in succeeds, once the check mark has shown.
  final VoidCallback? onSignedIn;
  final String title;
  final String subtitle;

  @override
  State<SignInFlow> createState() => _SignInFlowState();
}

class _SignInFlowState extends State<SignInFlow> {
  final _phone = TextEditingController();
  final _password = TextEditingController();
  Country _country = Country.parse('IN'); // India (+91) unless changed
  bool _changingNumber = false;
  bool _forcePhone = false;
  bool _showPassword = false;
  bool _signedInSent = false;
  int _errorTick = 0;
  String? _shownError;
  DateTime? _busySince;
  Timer? _clock;

  AccountController get a => widget.account;

  @override
  void initState() {
    super.initState();
    a.addListener(_onAccount);
    // A once-a-second tick for the countdowns.
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    a.removeListener(_onAccount);
    _clock?.cancel();
    _phone.dispose();
    _password.dispose();
    super.dispose();
  }

  void _onAccount() {
    if (!mounted) return;
    setState(() {
      if (a.busy) {
        _busySince ??= DateTime.now();
      } else {
        _busySince = null;
      }
      // A new error: shake the code boxes and clear them.
      if (a.error != null && a.error != _shownError && !a.busy) {
        _shownError = a.error;
        _errorTick++;
      }
      if (a.error == null) _shownError = null;
      if (a.step != AuthStep.needPhone && a.step != AuthStep.needQr) {
        _changingNumber = false;
        _forcePhone = false;
      }
    });
    if (a.step == AuthStep.ready && !_signedInSent) {
      _signedInSent = true;
      Future<void>.delayed(const Duration(milliseconds: 1500), () {
        if (mounted) widget.onSignedIn?.call();
      });
    }
  }

  _Stage get _stage {
    switch (a.step) {
      case AuthStep.starting:
        return a.error != null ? _Stage.problem : _Stage.connecting;
      case AuthStep.needPhone:
        return _Stage.phone;
      case AuthStep.needCode:
        return _changingNumber ? _Stage.phone : _Stage.code;
      case AuthStep.needPassword:
        return _changingNumber ? _Stage.phone : _Stage.password;
      case AuthStep.needQr:
        return _forcePhone ? _Stage.phone : _Stage.qr;
      case AuthStep.ready:
        return _Stage.done;
      case AuthStep.unsupported:
      case AuthStep.closed:
        return _Stage.problem;
    }
  }

  bool get _desktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  // ---- Actions ---------------------------------------------------------------

  String get _digits =>
      _phone.text.replaceAll(RegExp(r'\D'), '').replaceFirst(RegExp(r'^0+'), '');

  bool get _phoneValid => _digits.length >= 6;

  void _submitPhone() {
    if (!_phoneValid || a.busy || a.waitSeconds > 0) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _changingNumber = false;
      _forcePhone = false;
    });
    // The number stays in the box while it is sent.
    a.submitPhone('+${_country.phoneCode}$_digits');
  }

  void _pickCountry() {
    showCountryPicker(
      context: context,
      showPhoneCode: true,
      favorite: const ['IN', 'US', 'GB', 'AE'],
      countryListTheme: CountryListThemeData(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        bottomSheetHeight: 520,
        // The picker is built on Flutter's own field type.
        inputDecoration: const m.InputDecoration(
          hintText: 'Search country or code',
          prefixIcon: m.Icon(m.Icons.search),
        ),
      ),
      onSelect: (c) => setState(() => _country = c),
    );
  }

  // ---- Build -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final stage = _stage;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: PageTransitionSwitcher(
          duration: reduceMotion(context)
              ? Duration.zero
              : const Duration(milliseconds: 320),
          transitionBuilder: (child, animation, secondary) => SharedAxisTransition(
            animation: animation,
            secondaryAnimation: secondary,
            transitionType: SharedAxisTransitionType.horizontal,
            fillColor: Colors.transparent,
            child: child,
          ),
          child: KeyedSubtree(
            key: ValueKey(stage),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: switch (stage) {
                _Stage.connecting => _connecting(context),
                _Stage.phone => _phoneStep(context),
                _Stage.code => _codeStep(context),
                _Stage.password => _passwordStep(context),
                _Stage.qr => _qrStep(context),
                _Stage.done => _doneStep(context),
                _Stage.problem => _problemStep(context),
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(IconData icon, String title, String subtitle, {Color? tone}) {
    final scheme = Theme.of(context).colorScheme;
    final color = tone ?? scheme.primary;
    final badge = Container(
      width: 72,
      height: 72,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        shape: BoxShape.circle,
      ),
      child: Icon(icon, size: 34, color: color),
    );
    return Column(children: [
      reduceMotion(context)
          ? badge
          : badge.animate().scale(
                begin: const Offset(0.6, 0.6),
                end: const Offset(1, 1),
                duration: 380.ms,
                curve: Curves.easeOutBack,
              ),
      const SizedBox(height: 20),
      Text(title,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      Text(subtitle,
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.72), height: 1.45)),
    ]);
  }

  /// The big button. While waiting it becomes a spinner with a sentence that
  /// says what is happening.
  Widget _primary({
    required String label,
    required String busyLabel,
    required VoidCallback? onPressed,
  }) {
    final busy = a.busy;
    final slow = busy &&
        _busySince != null &&
        DateTime.now().difference(_busySince!).inSeconds >= 4;
    final wait = a.waitSeconds;
    return Column(children: [
      SizedBox(
        width: double.infinity,
        height: 54,
        child: FilledButton(
          onPressed: busy || wait > 0 ? null : onPressed,
          child: busy
              ? Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                  const SizedBox(width: 12),
                  Text(slow ? 'Still waiting for Telegram…' : busyLabel),
                ])
              : Text(wait > 0 ? 'Try again in ${wait}s' : label),
        ),
      ),
      if (busy)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: const LinearProgressIndicator(minHeight: 3),
          ),
        ),
      if (slow)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'This can take a few seconds on a slow connection.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
    ]);
  }

  Widget _errorLine() {
    final error = a.error;
    if (error == null || a.busy) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.error_outline, size: 18, color: scheme.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(friendlyAuthError(error, waitSeconds: a.waitSeconds),
              style: TextStyle(color: scheme.error)),
        ),
      ]),
    );
  }

  Widget _connecting(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      const SizedBox(height: 80),
      const CircularProgressIndicator(),
      const SizedBox(height: 20),
      Text('Connecting to Telegram…', style: Theme.of(context).textTheme.titleMedium),
    ]);
  }

  // ---- Phone ---------------------------------------------------------------

  Widget _phoneStep(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = a.busy;
    return Column(children: [
      _header(Icons.phone_iphone, widget.title, widget.subtitle),
      const SizedBox(height: 28),
      Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.outline),
        ),
        child: Row(children: [
          InkWell(
            borderRadius: const BorderRadius.horizontal(left: Radius.circular(16)),
            onTap: busy ? null : _pickCountry,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(_country.flagEmoji, style: const TextStyle(fontSize: 22)),
                const SizedBox(width: 8),
                Text('+${_country.phoneCode}',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                const Icon(Icons.arrow_drop_down),
              ]),
            ),
          ),
          Container(width: 1, height: 28, color: scheme.outlineVariant),
          Expanded(
            child: TextField(
              controller: _phone,
              enabled: !busy,
              autofocus: true,
              keyboardType: TextInputType.phone,
              textInputAction: TextInputAction.done,
              autofillHints: const [AutofillHints.telephoneNumberNational],
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9 ]'))],
              style: const TextStyle(fontSize: 18, letterSpacing: 0.5),
              decoration: const InputDecoration(
                hintText: 'Phone number',
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                filled: false,
                contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 18),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submitPhone(),
            ),
          ),
        ]),
      ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: Text(
          _country.displayNameNoCountryCode,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
      _errorLine(),
      const SizedBox(height: 20),
      _primary(
        label: 'Continue',
        busyLabel: 'Contacting Telegram…',
        onPressed: _phoneValid ? _submitPhone : null,
      ),
      if (_desktop && !busy) ...[
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: a.requestQr,
          icon: const Icon(Icons.qr_code_2),
          label: const Text('Sign in with a QR code instead'),
        ),
      ],
      const SizedBox(height: 16),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.lock_outline, size: 14, color: scheme.onSurface.withValues(alpha: 0.6)),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            'Your number goes only to Telegram. GramDrive has no server.',
            style: Theme.of(context).textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ),
      ]),
    ]);
  }

  // ---- Code ----------------------------------------------------------------

  String get _codeWhere => switch (a.codeKind) {
        'app' => 'We sent a code to your Telegram app on another device.',
        'sms' => 'We sent an SMS with the code to ${a.phoneNumber ?? 'your phone'}.',
        'call' => 'Telegram is calling ${a.phoneNumber ?? 'your phone'} with the code.',
        _ => 'Telegram sent you a login code.',
      };

  int get _resendIn {
    final sent = a.codeSentAt;
    if (sent == null) return 0;
    final left = a.codeTimeoutSeconds - DateTime.now().difference(sent).inSeconds;
    return left > 0 ? left : 0;
  }

  Widget _codeStep(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = '+${a.phoneNumber ?? '${_country.phoneCode}$_digits'}'
        .replaceFirst('++', '+');
    final left = _resendIn;
    return Column(children: [
      _header(
        Icons.sms_outlined,
        'Enter the code',
        a.codeKind == 'app'
            ? '$_codeWhere Open Telegram there and look for a message from "Telegram".'
            : _codeWhere,
      ),
      const SizedBox(height: 8),
      TextButton(
        onPressed: a.busy ? null : () => setState(() => _changingNumber = true),
        child: Text('$shown · Wrong number?'),
      ),
      const SizedBox(height: 12),
      _OtpField(
        length: a.codeLength,
        enabled: !a.busy,
        errorTick: _errorTick,
        hasError: a.error != null && !a.busy,
        onComplete: (code) => a.submitCode(code),
      ),
      if (a.busy)
        Padding(
          padding: const EdgeInsets.only(top: 20),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(width: 12),
            Text(
              (_busySince != null &&
                      DateTime.now().difference(_busySince!).inSeconds >= 4)
                  ? 'Still checking with Telegram…'
                  : 'Checking the code…',
            ),
          ]),
        ),
      if (a.busy)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: const LinearProgressIndicator(minHeight: 3),
          ),
        ),
      _errorLine(),
      const SizedBox(height: 24),
      if (a.canResend)
        left > 0
            ? Text(
                'You can ask for a new code in 0:${left.toString().padLeft(2, '0')}',
                style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.7)),
              )
            : TextButton.icon(
                onPressed: a.busy ? null : a.resendCode,
                icon: const Icon(Icons.refresh),
                label: const Text('Send the code again'),
              )
      else
        Text(
          'Nothing arrived? Check Telegram on your other device, or go back and '
          'try the number again.',
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.7)),
        ),
    ]);
  }

  // ---- Password --------------------------------------------------------------

  void _submitPassword() {
    if (_password.text.isEmpty || a.busy) return;
    a.submitPassword(_password.text);
  }

  Widget _passwordStep(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hint = a.hint;
    return Column(children: [
      _header(
        Icons.key_outlined,
        'Your two-step password',
        'This account has an extra password. Enter it to finish signing in.',
      ),
      const SizedBox(height: 28),
      TextField(
        controller: _password,
        enabled: !a.busy,
        autofocus: true,
        obscureText: !_showPassword,
        textInputAction: TextInputAction.done,
        autofillHints: const [AutofillHints.password],
        decoration: InputDecoration(
          labelText: 'Password',
          helperText: hint == null || hint.isEmpty ? null : 'Hint: $hint',
          suffixIcon: IconButton(
            tooltip: _showPassword ? 'Hide password' : 'Show password',
            icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
            onPressed: () => setState(() => _showPassword = !_showPassword),
          ),
        ),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _submitPassword(),
      ),
      _errorLine(),
      const SizedBox(height: 20),
      _primary(
        label: 'Continue',
        busyLabel: 'Checking the password…',
        onPressed: _password.text.isEmpty ? null : _submitPassword,
      ),
      const SizedBox(height: 14),
      Text(
        'Forgotten it? Reset it in Telegram. GramDrive cannot recover it.',
        textAlign: TextAlign.center,
        style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.65)),
      ),
    ]);
  }

  // ---- QR --------------------------------------------------------------------

  Widget _qrStep(BuildContext context) {
    final link = a.qrLink;
    return Column(children: [
      _header(
        Icons.qr_code_2,
        'Scan with your phone',
        'The quickest way if Telegram is already on your phone.',
      ),
      const SizedBox(height: 24),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
        ),
        child: link == null
            ? const SizedBox(
                width: 220,
                height: 220,
                child: Center(child: CircularProgressIndicator()),
              )
            : QrImageView(data: link, size: 220, backgroundColor: Colors.white),
      ),
      const SizedBox(height: 24),
      for (final (i, line) in const [
        'Open Telegram on your phone',
        'Go to Settings, then Devices',
        'Tap "Link Desktop Device" and point it at this code',
      ].indexed)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            CircleAvatar(
              radius: 12,
              backgroundColor:
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.15),
              child: Text('${i + 1}', style: const TextStyle(fontSize: 12)),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(line)),
          ]),
        ),
      _errorLine(),
      const SizedBox(height: 12),
      TextButton(
        onPressed: () => setState(() => _forcePhone = true),
        child: const Text('Use my phone number instead'),
      ),
    ]);
  }

  // ---- Done / problem ---------------------------------------------------------

  Widget _doneStep(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      const SizedBox(height: 60),
      _header(
        Icons.check_circle,
        'You are signed in',
        a.displayName == null || a.displayName!.isEmpty
            ? 'Welcome.'
            : 'Welcome, ${a.displayName}.',
        tone: const Color(0xFF34A853),
      ),
    ]);
  }

  Widget _problemStep(BuildContext context) {
    return Column(children: [
      const SizedBox(height: 40),
      _header(
        Icons.error_outline,
        'Could not start the sign-in',
        a.error ?? 'Something went wrong while connecting to Telegram.',
        tone: Theme.of(context).colorScheme.error,
      ),
    ]);
  }
}

/// The login code as separate boxes. One hidden field does the typing, so
/// pasting and autofill work, and the boxes only show the digits. It submits
/// by itself when the last digit is typed.
class _OtpField extends StatefulWidget {
  const _OtpField({
    required this.length,
    required this.enabled,
    required this.hasError,
    required this.errorTick,
    required this.onComplete,
  });
  final int length;
  final bool enabled;
  final bool hasError;
  final int errorTick;
  final ValueChanged<String> onComplete;

  @override
  State<_OtpField> createState() => _OtpFieldState();
}

class _OtpFieldState extends State<_OtpField> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  @override
  void didUpdateWidget(_OtpField old) {
    super.didUpdateWidget(old);
    // A wrong code: empty the boxes and let the person type again.
    if (old.errorTick != widget.errorTick) {
      _controller.clear();
      _focus.requestFocus();
    }
    if (!old.enabled && widget.enabled) _focus.requestFocus();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = _controller.text;
    final boxes = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < widget.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 46,
              height: 58,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: scheme.surfaceContainer,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: widget.hasError
                      ? scheme.error
                      : i == text.length && widget.enabled
                          ? scheme.primary
                          : scheme.outlineVariant,
                  width: i == text.length && widget.enabled ? 2 : 1,
                ),
              ),
              child: Text(
                i < text.length ? text[i] : '',
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
              ),
            ),
          ),
      ],
    );
    return Semantics(
      label: 'Login code, ${widget.length} digits',
      textField: true,
      child: GestureDetector(
        onTap: () => _focus.requestFocus(),
        child: Stack(alignment: Alignment.center, children: [
          // The field that really takes the typing, hidden behind the boxes.
          Positioned.fill(
            child: Opacity(
              opacity: 0,
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                enabled: widget.enabled,
                autofocus: true,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(widget.length),
                ],
                showCursor: false,
                onChanged: (v) {
                  setState(() {});
                  if (v.length == widget.length) widget.onComplete(v);
                },
              ),
            ),
          ),
          IgnorePointer(
            child: reduceMotion(context)
                ? boxes
                : Animate(
                    key: ValueKey(widget.errorTick),
                    autoPlay: widget.errorTick > 0,
                    effects: [ShakeEffect(duration: 400.ms, hz: 5, offset: const Offset(8, 0))],
                    child: boxes,
                  ),
          ),
        ]),
      ),
    );
  }
}
