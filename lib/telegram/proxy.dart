/// A proxy for reaching Telegram where it is blocked.
enum ProxyKind { socks5, http, mtproto }

class ProxyConfig {
  ProxyConfig({
    required this.kind,
    required this.server,
    required this.port,
    this.username = '',
    this.password = '',
    this.secret = '',
  });

  final ProxyKind kind;
  final String server;
  final int port;
  final String username;
  final String password;

  /// MTProto proxies only.
  final String secret;

  String get label => '${switch (kind) {
        ProxyKind.socks5 => 'SOCKS5',
        ProxyKind.http => 'HTTP',
        ProxyKind.mtproto => 'MTProto',
      }} $server:$port';

  Map<String, dynamic> toType() => switch (kind) {
        ProxyKind.socks5 => {'@type': 'proxyTypeSocks5', 'username': username, 'password': password},
        ProxyKind.http => {
            '@type': 'proxyTypeHttp',
            'username': username,
            'password': password,
            'http_only': false,
          },
        ProxyKind.mtproto => {'@type': 'proxyTypeMtproto', 'secret': secret},
      };

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'server': server,
        'port': port,
        'username': username,
        'password': password,
        'secret': secret,
      };

  factory ProxyConfig.fromJson(Map<String, dynamic> j) => ProxyConfig(
        kind: ProxyKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => ProxyKind.socks5),
        server: '${j['server']}',
        port: (j['port'] as num).toInt(),
        username: '${j['username'] ?? ''}',
        password: '${j['password'] ?? ''}',
        secret: '${j['secret'] ?? ''}',
      );
}

/// Why a proxy setting is not usable, or null when it is fine.
String? checkProxy(ProxyConfig c) {
  if (c.server.trim().isEmpty) return 'Enter the proxy address.';
  if (c.port < 1 || c.port > 65535) return 'The port must be between 1 and 65535.';
  if (c.kind == ProxyKind.mtproto && c.secret.trim().isEmpty) {
    return 'An MTProto proxy needs its secret.';
  }
  return null;
}

/// Reads the links proxies are shared as: tg://socks?server=..&port=..,
/// tg://proxy?server=..&port=..&secret=.. and the same on https://t.me/.
/// Returns null when the text is not such a link.
ProxyConfig? parseProxyLink(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null) return null;
  final String? kindWord;
  if (uri.scheme == 'tg') {
    kindWord = uri.host;
  } else if ((uri.scheme == 'https' || uri.scheme == 'http') &&
      (uri.host == 't.me' || uri.host == 'telegram.me')) {
    kindWord = uri.pathSegments.isEmpty ? null : uri.pathSegments.first;
  } else {
    return null;
  }
  final q = uri.queryParameters;
  final server = q['server'];
  final port = int.tryParse(q['port'] ?? '');
  if (server == null || server.isEmpty || port == null) return null;
  switch (kindWord) {
    case 'socks':
      return ProxyConfig(
        kind: ProxyKind.socks5,
        server: server,
        port: port,
        username: q['user'] ?? '',
        password: q['pass'] ?? '',
      );
    case 'proxy':
      final secret = q['secret'];
      if (secret == null || secret.isEmpty) return null;
      return ProxyConfig(kind: ProxyKind.mtproto, server: server, port: port, secret: secret);
    default:
      return null;
  }
}
