import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'td_service.dart';

const _apiIdRaw = String.fromEnvironment('TG_API_ID');
const _apiHash = String.fromEnvironment('TG_API_HASH');

bool get hasApiCredentials =>
    int.tryParse(_apiIdRaw) != null &&
    _apiHash.length == 32 &&
    !_apiHash.startsWith('PASTE');

enum AuthStep {
  starting,
  needPhone,
  needCode,
  needPassword,
  needQr,
  ready,
  unsupported,
  closed,
}

/// One Telegram account (for example the Vault or the Mirror).
/// Each account has its own TDLib database, encryption key and session, so the
/// two never share a login.
class AccountController extends ChangeNotifier {
  AccountController({required this.id, required this.label});

  final String id;
  String label;

  /// A short line shown under the title while this account is signed out.
  String? note;

  AuthStep step = AuthStep.starting;
  String? error;
  String? displayName;
  String? hint;
  bool busy = false;

  // What Telegram tells us during sign-in, for the sign-in screens.
  String? phoneNumber;

  /// How many digits the login code has.
  int codeLength = 5;

  /// Where the code went: 'app' (Telegram on another device), 'sms',
  /// 'call' or 'other'.
  String codeKind = 'app';
  int codeTimeoutSeconds = 0;
  DateTime? codeSentAt;
  bool canResend = false;

  /// The address shown as a QR code, when signing in by QR.
  String? qrLink;

  /// Set when Telegram asks us to wait before trying again.
  DateTime? waitUntil;

  int get waitSeconds {
    final until = waitUntil;
    if (until == null) return 0;
    final left = until.difference(DateTime.now()).inSeconds + 1;
    return left > 0 ? left : 0;
  }

  TdClient? _client;
  TdClient get client => _client!;
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(accountName: 'gramdrive', usesDataProtectionKeychain: false),
  );

  Future<void> start() async {
    if (!hasApiCredentials) {
      error = 'Add your api_id and api_hash to secrets.json and run with '
          '--dart-define-from-file=secrets.json';
      notifyListeners();
      return;
    }
    await TdService.instance.start();
    final client = TdService.instance.createClient();
    _client = client;
    client.updates.listen((update) {
      // Updates from a client that was replaced are ignored.
      if (identical(client, _client)) _onUpdate(update);
    });
  }

  void setLabel(String value) {
    label = value;
    notifyListeners();
  }

  /// Signs this slot out and wipes its local data, ready for a different
  /// account. Works even if Telegram has already closed the old account.
  Future<void> wipeAndRestart() async {
    final old = _client;
    step = AuthStep.starting;
    error = null;
    displayName = null;
    busy = true;
    notifyListeners();
    for (final request in const ['logOut', 'destroy']) {
      try {
        await old
            ?.send({'@type': request})
            .timeout(const Duration(seconds: 15));
      } catch (_) {
        // The account may already be gone: carry on wiping.
      }
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    final root = await getApplicationSupportDirectory();
    final dir = Directory(p.join(root.path, 'accounts', id));
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
    await _storage.delete(key: 'db_key_$id');
    _client = null;
    await start();
  }

  Future<String> _databaseKey() async {
    final name = 'db_key_$id';
    var key = await _storage.read(key: name);
    if (key == null) {
      final random = Random.secure();
      key = base64.encode(List<int>.generate(32, (_) => random.nextInt(256)));
      await _storage.write(key: name, value: key);
    }
    return key;
  }

  Future<void> _onUpdate(Map<String, dynamic> update) async {
    if (update['@type'] != 'updateAuthorizationState') return;
    final state = update['authorization_state'] as Map<String, dynamic>;
    switch (state['@type']) {
      case 'authorizationStateWaitTdlibParameters':
        final root = await getApplicationSupportDirectory();
        final dir = p.join(root.path, 'accounts', id);
        await _run({
          '@type': 'setTdlibParameters',
          'use_test_dc': false,
          'database_directory': p.join(dir, 'db'),
          'files_directory': p.join(dir, 'files'),
          'database_encryption_key': await _databaseKey(),
          'use_file_database': true,
          'use_chat_info_database': true,
          'use_message_database': true,
          'use_secret_chats': false,
          'api_id': int.parse(_apiIdRaw),
          'api_hash': _apiHash,
          'system_language_code': 'en',
          'device_model': 'GramDrive',
          'system_version': '',
          'application_version': '0.1.0',
        });
      case 'authorizationStateWaitPhoneNumber':
        qrLink = null;
        _set(AuthStep.needPhone);
      case 'authorizationStateWaitOtherDeviceConfirmation':
        qrLink = state['link'] as String?;
        _set(AuthStep.needQr);
      case 'authorizationStateWaitCode':
        final info = (state['code_info'] as Map?)?.cast<String, dynamic>() ?? {};
        final type = (info['type'] as Map?)?.cast<String, dynamic>() ?? {};
        phoneNumber = info['phone_number'] as String? ?? phoneNumber;
        codeLength = (type['length'] as int?) ?? 5;
        codeKind = switch (type['@type']) {
          'authenticationCodeTypeTelegramMessage' => 'app',
          'authenticationCodeTypeSms' ||
          'authenticationCodeTypeSmsWord' ||
          'authenticationCodeTypeSmsPhrase' =>
            'sms',
          'authenticationCodeTypeCall' ||
          'authenticationCodeTypeFlashCall' ||
          'authenticationCodeTypeMissedCall' =>
            'call',
          _ => 'other',
        };
        codeTimeoutSeconds = (info['timeout'] as int?) ?? 0;
        codeSentAt = DateTime.now();
        canResend = info['next_type'] != null;
        _set(AuthStep.needCode);
      case 'authorizationStateWaitPassword':
        hint = (state['password_hint'] as String?)?.trim();
        _set(AuthStep.needPassword);
      case 'authorizationStateReady':
        // Never show this account as online: it only works in the background.
        await _run({
          '@type': 'setOption',
          'name': 'online',
          'value': {'@type': 'optionValueBoolean', 'value': false},
        });
        final me = await _client!.send({'@type': 'getMe'});
        displayName = [me['first_name'], me['last_name']]
            .where((s) => s != null && '$s'.isNotEmpty)
            .join(' ');
        _set(AuthStep.ready);
        // Telegram keeps downloaded copies on this device; keep that cache
        // to a few GB and drop what has not been used for a week.
        unawaited(_client!.send({
          '@type': 'optimizeStorage',
          'size': 4 * 1024 * 1024 * 1024,
          'ttl': 7 * 24 * 3600,
          'count': -1,
          'immunity_delay': 3600,
          'file_types': [],
          'chat_ids': [],
          'exclude_chat_ids': [],
          'return_deleted_file_statistics': false,
          'chat_limit': 0,
        }).then((_) {}, onError: (_) {}));
      case 'authorizationStateClosed':
        _set(AuthStep.closed);
      default:
        error = 'Login step not supported yet: ${state['@type']}';
        _set(AuthStep.unsupported);
    }
  }

  void _set(AuthStep next) {
    step = next;
    busy = false;
    notifyListeners();
  }

  Future<void> _run(Map<String, dynamic> request) async {
    error = null;
    busy = true;
    notifyListeners();
    try {
      await _client!.send(request);
    } on TdError catch (e) {
      error = e.message;
      if (e.code == 429) {
        // "Too Many Requests: retry after 38": honour it, do not hammer.
        final seconds =
            int.tryParse(RegExp(r'(\d+)').firstMatch(e.message)?.group(1) ?? '') ?? 30;
        waitUntil = DateTime.now().add(Duration(seconds: seconds));
      }
      busy = false;
      notifyListeners();
    }
  }

  /// Asks Telegram to send the code again (by the next method it offers).
  Future<void> resendCode() => _run({'@type': 'resendAuthenticationCode'});

  /// Signs in by scanning a QR code with Telegram on another device.
  Future<void> requestQr() =>
      _run({'@type': 'requestQrCodeAuthentication', 'other_user_ids': []});

  Future<void> submitPhone(String phone) => _run({
        '@type': 'setAuthenticationPhoneNumber',
        'phone_number': phone.trim(),
      });

  Future<void> submitCode(String code) =>
      _run({'@type': 'checkAuthenticationCode', 'code': code.trim()});

  Future<void> submitPassword(String password) =>
      _run({'@type': 'checkAuthenticationPassword', 'password': password});

  /// Signs out of this account and removes its local data.
  Future<void> logOut() => _run({'@type': 'logOut'});
}
