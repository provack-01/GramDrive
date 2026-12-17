import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/platform/app_log.dart';
import 'package:gramdrive/platform/update_check.dart';
import 'package:gramdrive/telegram/proxy.dart';

void main() {
  group('log cleaning', () {
    test('keys, tokens, hashes, e-mails, phones and user names are hidden', () {
      final raw = 'token=abcdef12345 and Authorization: Basic ZGVhZGJlZWY= '
          'sha ${'a1' * 32} mail me@example.com call +91 98765 43210 '
          r'file C:\Users\Alice\Documents\x.txt and /home/bob/x';
      final clean = redactLog(raw);
      expect(clean, isNot(contains('abcdef12345')));
      expect(clean, isNot(contains('ZGVhZGJlZWY=')));
      expect(clean, isNot(contains('a1a1a1a1')));
      expect(clean, isNot(contains('me@example.com')));
      expect(clean, isNot(contains('98765')));
      expect(clean, isNot(contains('Alice')));
      expect(clean, isNot(contains('bob')));
      expect(clean, contains('x.txt'));
    });

    test('ordinary text is left alone', () {
      expect(redactLog('Upload failed: Part 2 of 3'), 'Upload failed: Part 2 of 3');
    });
  });

  group('versions', () {
    test('newer, same, older and unreadable', () {
      expect(isNewerVersion('0.1.0', 'v0.2.0'), isTrue);
      expect(isNewerVersion('0.1.0+1', '0.1.1'), isTrue);
      expect(isNewerVersion('1.2.3', '1.2.3'), isFalse);
      expect(isNewerVersion('1.2.3', '1.2.2'), isFalse);
      expect(isNewerVersion('0.9.9', '1.0.0'), isTrue);
      expect(isNewerVersion('1.0.0', 'nightly'), isFalse);
      expect(isNewerVersion('bad', '1.0.0'), isFalse);
    });
  });

  group('proxy', () {
    test('a SOCKS link', () {
      final c = parseProxyLink('tg://socks?server=1.2.3.4&port=1080&user=u&pass=p')!;
      expect(c.kind, ProxyKind.socks5);
      expect(c.server, '1.2.3.4');
      expect(c.port, 1080);
      expect(c.username, 'u');
      expect(c.toType()['@type'], 'proxyTypeSocks5');
    });

    test('an MTProto link, on tg:// and on t.me', () {
      for (final link in [
        'tg://proxy?server=p.example.org&port=443&secret=dd1234abcd',
        'https://t.me/proxy?server=p.example.org&port=443&secret=dd1234abcd',
      ]) {
        final c = parseProxyLink(link)!;
        expect(c.kind, ProxyKind.mtproto);
        expect(c.secret, 'dd1234abcd');
        expect(c.toType(), {'@type': 'proxyTypeMtproto', 'secret': 'dd1234abcd'});
      }
    });

    test('things that are not proxy links', () {
      expect(parseProxyLink('hello'), isNull);
      expect(parseProxyLink('https://example.com/proxy?server=a&port=1'), isNull);
      expect(parseProxyLink('tg://proxy?server=a&port=1'), isNull); // no secret
      expect(parseProxyLink('tg://socks?server=a'), isNull); // no port
    });

    test('checking and saving a setting', () {
      expect(checkProxy(ProxyConfig(kind: ProxyKind.socks5, server: '', port: 1)), isNotNull);
      expect(checkProxy(ProxyConfig(kind: ProxyKind.socks5, server: 'a', port: 0)), isNotNull);
      expect(checkProxy(ProxyConfig(kind: ProxyKind.mtproto, server: 'a', port: 1)), isNotNull);
      final ok = ProxyConfig(kind: ProxyKind.http, server: 'a', port: 8080, username: 'u', password: 'p');
      expect(checkProxy(ok), isNull);
      expect(ProxyConfig.fromJson(ok.toJson()).label, 'HTTP a:8080');
    });
  });
}
