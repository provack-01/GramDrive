import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/dav/dav_server.dart';

/// A tiny in-memory drive to exercise the server without Telegram.
class FakeBackend implements DavBackend {
  final files = <String, List<int>>{'docs/a.txt': utf8.encode('0123456789')};
  final folders = <String>{'', 'docs'};

  String _parent(String p) => p.contains('/') ? p.substring(0, p.lastIndexOf('/')) : '';
  String _name(String p) => p.split('/').last;

  @override
  Future<DavNode?> stat(String path) async {
    if (folders.contains(path)) return DavNode(name: _name(path), isFolder: true);
    final f = files[path];
    return f == null ? null : DavNode(name: _name(path), isFolder: false, size: f.length);
  }

  @override
  Future<List<DavNode>> list(String path) async => [
        for (final f in folders)
          if (f.isNotEmpty && _parent(f) == path) DavNode(name: _name(f), isFolder: true),
        for (final e in files.entries)
          if (_parent(e.key) == path) DavNode(name: _name(e.key), isFolder: false, size: e.value.length),
      ];

  @override
  Stream<List<int>> read(String path, int start, int end) async* {
    final data = files[path]!;
    yield data.sublist(start, end);
  }

  @override
  Future<void> createFolder(String path) async => folders.add(path);

  @override
  Future<void> put(String path, File staged, int size) async {
    files[path] = await staged.readAsBytes();
    await staged.delete();
  }

  @override
  Future<void> delete(String path) async {
    files.remove(path);
    folders.remove(path);
  }

  @override
  Future<void> move(String from, String to) async {
    files[to] = files.remove(from)!;
  }
}

void main() {
  late DavServer server;
  late FakeBackend backend;
  late HttpClient client;
  late Directory tmp;
  const auth = 'Basic ';

  String login(String token) => auth + base64.encode(utf8.encode('gramdrive:$token'));

  Future<HttpClientResponse> call(String method, String path,
      {String? body, Map<String, String> headers = const {}, bool withLogin = true}) async {
    final req = await client.openUrl(method, Uri.parse('http://127.0.0.1:${server.port}$path'));
    if (withLogin) req.headers.set('authorization', login('secret-token'));
    headers.forEach(req.headers.set);
    if (body != null) req.add(utf8.encode(body));
    return req.close();
  }

  Future<String> text(HttpClientResponse r) => utf8.decoder.bind(r).join();

  setUp(() async {
    backend = FakeBackend();
    tmp = Directory.systemTemp.createTempSync('gddav');
    server = DavServer(backend, token: 'secret-token', stagingDir: tmp);
    await server.start();
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  test('refuses requests without the password, and web pages', () async {
    expect((await call('PROPFIND', '/', withLogin: false)).statusCode, 401);
    final wrong = await client.openUrl('GET', Uri.parse('http://127.0.0.1:${server.port}/docs/a.txt'));
    wrong.headers.set('authorization', login('wrong'));
    expect((await wrong.close()).statusCode, 401);
    expect((await call('GET', '/docs/a.txt', headers: {'origin': 'http://evil.example'})).statusCode, 403);
    final rebinding = await client.openUrl('GET', Uri.parse('http://127.0.0.1:${server.port}/'));
    rebinding.headers.set('authorization', login('secret-token'));
    rebinding.headers.host = 'evil.example';
    expect((await rebinding.close()).statusCode, 403);
  });

  test('lists folders and files', () async {
    final r = await call('PROPFIND', '/docs/', headers: {'depth': '1'});
    expect(r.statusCode, 207);
    final xml = await text(r);
    expect(xml, contains('<D:href>/docs/</D:href>'));
    expect(xml, contains('<D:href>/docs/a.txt</D:href>'));
    expect(xml, contains('<D:getcontentlength>10</D:getcontentlength>'));
    expect((await call('PROPFIND', '/nope')).statusCode, 404);
  });

  test('reads a whole file and byte ranges', () async {
    final all = await call('GET', '/docs/a.txt');
    expect(await text(all), '0123456789');
    expect(all.headers.value('accept-ranges'), 'bytes');

    final part = await call('GET', '/docs/a.txt', headers: {'range': 'bytes=2-5'});
    expect(part.statusCode, 206);
    expect(part.headers.value('content-range'), 'bytes 2-5/10');
    expect(await text(part), '2345');

    final tail = await call('GET', '/docs/a.txt', headers: {'range': 'bytes=-3'});
    expect(await text(tail), '789');
    final open = await call('GET', '/docs/a.txt', headers: {'range': 'bytes=8-'});
    expect(await text(open), '89');
    expect((await call('GET', '/docs/a.txt', headers: {'range': 'bytes=50-'})).statusCode, 416);
  });

  test('uploads, makes folders, moves and deletes', () async {
    expect((await call('PUT', '/docs/b.txt', body: 'hello')).statusCode, 201);
    expect(utf8.decode(backend.files['docs/b.txt']!), 'hello');
    expect((await call('PUT', '/docs/b.txt', body: 'again')).statusCode, 204);
    expect(tmp.listSync(), isEmpty); // staged copies were handed over

    expect((await call('MKCOL', '/photos')).statusCode, 201);
    expect(backend.folders, contains('photos'));
    expect((await call('MKCOL', '/photos')).statusCode, 405);

    final move = await call('MOVE', '/docs/b.txt',
        headers: {'destination': 'http://127.0.0.1:${server.port}/photos/c.txt'});
    expect(move.statusCode, 201);
    expect(backend.files.containsKey('photos/c.txt'), isTrue);

    expect((await call('DELETE', '/photos/c.txt')).statusCode, 204);
    expect((await call('DELETE', '/photos/c.txt')).statusCode, 404);
  });

  test('paths that climb out reach nothing', () async {
    // The HTTP client tidies ".." away, so send the request by hand.
    final socket = await Socket.connect('127.0.0.1', server.port);
    socket.write('GET /docs/../../secret HTTP/1.1\r\n'
        'Host: 127.0.0.1\r\n'
        'Authorization: ${login('secret-token')}\r\n'
        'Connection: close\r\n\r\n');
    final reply = await utf8.decoder.bind(socket).join();
    // Dart's server resolves ".." itself, so this lands on /secret, which
    // does not exist. Nothing outside the drive can be reached either way.
    expect(reply, startsWith('HTTP/1.1 404'));
    await socket.close();
  });

  test('names with spaces and symbols survive', () async {
    await call('PUT', '/docs/my%20photo%20%231.txt', body: 'x');
    expect(backend.files.containsKey('docs/my photo #1.txt'), isTrue);
    final xml = await text(await call('PROPFIND', '/docs/', headers: {'depth': '1'}));
    expect(xml, contains('my%20photo%20%231.txt'));
  });
}
