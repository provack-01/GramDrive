import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'account.dart';
import 'proxy.dart';
import 'td_service.dart';

/// Keeps the chosen proxy (it can hold a password, so it lives in the system's
/// secure storage) and gives it to every account.
class ProxyService {
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(accountName: 'gramdrive', usesDataProtectionKeychain: false),
  );
  static const _key = 'telegram_proxy';

  static Future<ProxyConfig?> load() async {
    try {
      final text = await _storage.read(key: _key);
      if (text == null) return null;
      return ProxyConfig.fromJson((jsonDecode(text) as Map).cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(ProxyConfig? c) async {
    if (c == null) {
      await _storage.delete(key: _key);
    } else {
      await _storage.write(key: _key, value: jsonEncode(c.toJson()));
    }
  }

  /// Turns the proxy on for each account, or off when [c] is null. Returns a
  /// problem in words, or null when it went fine.
  static Future<String?> apply(Iterable<AccountController> accounts, ProxyConfig? c) async {
    String? problem;
    for (final a in accounts) {
      try {
        if (c == null) {
          await a.client.send({'@type': 'disableProxy'});
        } else {
          await _add(a, c);
        }
      } on TdError catch (e) {
        problem = e.message;
      } catch (_) {
        // The account has not started yet: it is set when it does.
      }
    }
    return problem;
  }

  static Future<void> _add(AccountController a, ProxyConfig c) async {
    try {
      await a.client.send({
        '@type': 'addProxy',
        'server': c.server,
        'port': c.port,
        'enable': true,
        'type': c.toType(),
      });
    } on TdError {
      // Newer versions of the library wrap the settings in one object.
      await a.client.send({
        '@type': 'addProxy',
        'proxy': {'@type': 'proxy', 'server': c.server, 'port': c.port, 'type': c.toType()},
        'enable': true,
      });
    }
  }

  /// Gives the saved proxy to accounts that have just started.
  static Future<void> applyStored(Iterable<AccountController> accounts) async {
    final c = await load();
    if (c != null) await apply(accounts, c);
  }
}
