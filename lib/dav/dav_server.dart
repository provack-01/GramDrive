import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// A file or folder as the WebDAV server sees it.
class DavNode {
  DavNode({
    required this.name,
    required this.isFolder,
    this.size = 0,
    DateTime? modified,
  }) : modified = modified ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  final String name;
  final bool isFolder;
  final int size;
  final DateTime modified;
}

/// What the drive stores. The server only translates WebDAV to these calls.
abstract class DavBackend {
  /// [path] is '' for the top, otherwise 'folder/sub/file.ext'.
  Future<DavNode?> stat(String path);
  Future<List<DavNode>> list(String path);

  /// The bytes [start, end) of a file, in order, as they become available.
  Stream<List<int>> read(String path, int start, int end);

  Future<void> createFolder(String path);

  /// Takes over [staged] (a temporary file holding the whole upload).
  Future<void> put(String path, File staged, int size);
  Future<void> delete(String path);
  Future<void> move(String from, String to);
}

/// A WebDAV server for the virtual drive.
///
/// It only listens on this computer (127.0.0.1), needs a password that
/// changes per install, and refuses requests that come from web pages or
/// carry a foreign Host header, so nothing else on the machine or in a
/// browser can read the drive.
class DavServer {
  DavServer(this.backend, {required this.token, required this.stagingDir});

  final DavBackend backend;
  final String token;
  final Directory stagingDir;
  static const user = 'gramdrive';

  HttpServer? _server;
  int get port => _server?.port ?? 0;
  bool get running => _server != null;

  Future<int> start({int port = 0}) async {
    if (_server != null) return _server!.port;
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    }
    _server!.listen(_handle, onError: (_) {});
    return _server!.port;
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    await s?.close(force: true);
  }

  // ---- Requests ----------------------------------------------------------

  bool _authorised(HttpRequest req) {
    final host = req.headers.host ?? '';
    if (host != '127.0.0.1' && host != 'localhost') return false;
    return true;
  }

  bool _hasLogin(HttpRequest req) {
    final header = req.headers.value('authorization') ?? '';
    if (!header.startsWith('Basic ')) return false;
    try {
      final decoded = utf8.decode(base64.decode(header.substring(6)));
      final expected = '$user:$token';
      if (decoded.length != expected.length) return false;
      var diff = 0;
      for (var i = 0; i < expected.length; i++) {
        diff |= decoded.codeUnitAt(i) ^ expected.codeUnitAt(i);
      }
      return diff == 0;
    } catch (_) {
      return false;
    }
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      // Web pages must never reach the drive.
      if (!_authorised(req) || req.headers.value('origin') != null) {
        res.statusCode = HttpStatus.forbidden;
        await req.drain<void>();
        await res.close();
        return;
      }
      if (!_hasLogin(req)) {
        res.statusCode = HttpStatus.unauthorized;
        res.headers.set('www-authenticate', 'Basic realm="GramDrive"');
        await req.drain<void>();
        await res.close();
        return;
      }
      final path = _pathOf(req.uri);
      if (path == null) {
        res.statusCode = HttpStatus.badRequest;
        await req.drain<void>();
        await res.close();
        return;
      }
      switch (req.method) {
        case 'OPTIONS':
          await _options(req);
        case 'PROPFIND':
          await _propfind(req, path);
        case 'PROPPATCH':
          await _proppatch(req, path);
        case 'GET':
        case 'HEAD':
          await _get(req, path);
        case 'PUT':
          await _put(req, path);
        case 'MKCOL':
          await _mkcol(req, path);
        case 'DELETE':
          await _delete(req, path);
        case 'MOVE':
          await _move(req, path);
        case 'LOCK':
          await _lock(req);
        case 'UNLOCK':
          res.statusCode = HttpStatus.noContent;
          await req.drain<void>();
          await res.close();
        default:
          res.statusCode = HttpStatus.notImplemented;
          await req.drain<void>();
          await res.close();
      }
    } catch (_) {
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {
        // The connection is already gone.
      }
    }
  }

  /// '' for the top, otherwise 'a/b/c'. Null for anything suspicious.
  String? _pathOf(Uri uri) {
    final parts = <String>[];
    for (final s in uri.pathSegments) {
      if (s.isEmpty) continue;
      if (s == '..' || s == '.' || s.contains('\\') || s.contains('\u0000')) {
        return null;
      }
      parts.add(s);
    }
    return parts.join('/');
  }

  String _href(String path, bool folder) {
    final encoded = path.isEmpty
        ? ''
        : path.split('/').map(Uri.encodeComponent).join('/');
    return '/$encoded${folder && encoded.isNotEmpty ? '/' : ''}';
  }

  String _join(String folder, String name) =>
      folder.isEmpty ? name : '$folder/$name';

  Future<void> _options(HttpRequest req) async {
    final res = req.response;
    res.statusCode = HttpStatus.ok;
    res.headers
      ..set('DAV', '1, 2')
      ..set('MS-Author-Via', 'DAV')
      ..set('Allow',
          'OPTIONS, PROPFIND, PROPPATCH, GET, HEAD, PUT, MKCOL, DELETE, MOVE, LOCK, UNLOCK')
      ..set('Content-Length', '0');
    await req.drain<void>();
    await res.close();
  }

  static String _escape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  static String httpDate(DateTime t) {
    final u = t.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${_days[u.weekday - 1]}, ${two(u.day)} ${_months[u.month - 1]} '
        '${u.year} ${two(u.hour)}:${two(u.minute)}:${two(u.second)} GMT';
  }

  String _entryXml(String path, DavNode n) {
    final folder = n.isFolder;
    final name = path.isEmpty ? '' : path.split('/').last;
    return '<D:response><D:href>${_escape(_href(path, folder))}</D:href>'
        '<D:propstat><D:prop>'
        '<D:displayname>${_escape(name)}</D:displayname>'
        '<D:resourcetype>${folder ? '<D:collection/>' : ''}</D:resourcetype>'
        '<D:getlastmodified>${httpDate(n.modified)}</D:getlastmodified>'
        '<D:creationdate>${n.modified.toUtc().toIso8601String()}</D:creationdate>'
        '${folder ? '' : '<D:getcontentlength>${n.size}</D:getcontentlength>'
            '<D:getcontenttype>${contentType(name)}</D:getcontenttype>'
            '<D:getetag>"${n.size}-${n.modified.millisecondsSinceEpoch}"</D:getetag>'}'
        '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>';
  }

  Future<void> _propfind(HttpRequest req, String path) async {
    final res = req.response;
    await req.drain<void>();
    final node = await backend.stat(path);
    if (node == null) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    final depth = req.headers.value('depth') ?? '1';
    final xml = StringBuffer(
        '<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">');
    xml.write(_entryXml(path, node));
    if (node.isFolder && depth != '0') {
      for (final child in await backend.list(path)) {
        xml.write(_entryXml(_join(path, child.name), child));
      }
    }
    xml.write('</D:multistatus>');
    final body = utf8.encode(xml.toString());
    res.statusCode = 207;
    res.headers
      ..contentType = ContentType('application', 'xml', charset: 'utf-8')
      ..contentLength = body.length;
    res.add(body);
    await res.close();
  }

  Future<void> _proppatch(HttpRequest req, String path) async {
    final res = req.response;
    await req.drain<void>();
    // Setting times and attributes is accepted and ignored.
    final body = utf8.encode('<?xml version="1.0" encoding="utf-8"?>'
        '<D:multistatus xmlns:D="DAV:"><D:response>'
        '<D:href>${_escape(_href(path, false))}</D:href>'
        '<D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat>'
        '</D:response></D:multistatus>');
    res.statusCode = 207;
    res.headers
      ..contentType = ContentType('application', 'xml', charset: 'utf-8')
      ..contentLength = body.length;
    res.add(body);
    await res.close();
  }

  Future<void> _get(HttpRequest req, String path) async {
    final res = req.response;
    await req.drain<void>();
    final node = await backend.stat(path);
    if (node == null) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    if (node.isFolder) {
      res.statusCode = HttpStatus.methodNotAllowed;
      await res.close();
      return;
    }
    final size = node.size;
    var start = 0;
    var end = size;
    var status = HttpStatus.ok;
    final range = req.headers.value('range');
    if (range != null && range.startsWith('bytes=') && !range.contains(',')) {
      final spec = range.substring(6);
      final dash = spec.indexOf('-');
      final a = spec.substring(0, dash);
      final b = spec.substring(dash + 1);
      try {
        if (a.isEmpty) {
          start = max(0, size - int.parse(b));
        } else {
          start = int.parse(a);
          end = b.isEmpty ? size : min(size, int.parse(b) + 1);
        }
        if (start >= size || start >= end) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set('content-range', 'bytes */$size');
          await res.close();
          return;
        }
        status = HttpStatus.partialContent;
      } on FormatException {
        start = 0;
        end = size;
      }
    }
    res.statusCode = status;
    res.headers
      ..set('accept-ranges', 'bytes')
      ..set('last-modified', httpDate(node.modified))
      ..set('etag', '"${node.size}-${node.modified.millisecondsSinceEpoch}"')
      ..set('content-type', contentType(node.name))
      ..contentLength = end - start;
    if (status == HttpStatus.partialContent) {
      res.headers.set('content-range', 'bytes $start-${end - 1}/$size');
    }
    if (req.method == 'HEAD' || end == start) {
      await res.close();
      return;
    }
    try {
      await res.addStream(backend.read(path, start, end));
      await res.close();
    } catch (_) {
      // The data stopped arriving: cut the connection so the client sees a
      // failure and not a silently short file.
      try {
        await res.detachSocket(writeHeaders: false).then((s) => s.destroy());
      } catch (_) {}
    }
  }

  Future<void> _put(HttpRequest req, String path) async {
    final res = req.response;
    if (path.isEmpty) {
      res.statusCode = HttpStatus.methodNotAllowed;
      await req.drain<void>();
      await res.close();
      return;
    }
    await stagingDir.create(recursive: true);
    final staged = File(
        '${stagingDir.path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}.part');
    final sink = staged.openWrite();
    try {
      await sink.addStream(req);
    } finally {
      await sink.close();
    }
    final existing = await backend.stat(path);
    if (existing != null && existing.isFolder) {
      await staged.delete();
      res.statusCode = HttpStatus.methodNotAllowed;
      await res.close();
      return;
    }
    await backend.put(path, staged, await staged.length());
    res.statusCode = existing == null ? HttpStatus.created : HttpStatus.noContent;
    await res.close();
  }

  Future<void> _mkcol(HttpRequest req, String path) async {
    final res = req.response;
    await req.drain<void>();
    if (path.isEmpty || await backend.stat(path) != null) {
      res.statusCode = HttpStatus.methodNotAllowed;
    } else {
      await backend.createFolder(path);
      res.statusCode = HttpStatus.created;
    }
    await res.close();
  }

  Future<void> _delete(HttpRequest req, String path) async {
    final res = req.response;
    await req.drain<void>();
    if (path.isEmpty || await backend.stat(path) == null) {
      res.statusCode = HttpStatus.notFound;
    } else {
      await backend.delete(path);
      res.statusCode = HttpStatus.noContent;
    }
    await res.close();
  }

  Future<void> _move(HttpRequest req, String path) async {
    final res = req.response;
    await req.drain<void>();
    final destination = req.headers.value('destination');
    final target = destination == null ? null : _pathOf(Uri.parse(destination));
    if (target == null || path.isEmpty || target.isEmpty) {
      res.statusCode = HttpStatus.badRequest;
      await res.close();
      return;
    }
    if (await backend.stat(path) == null) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    final existing = await backend.stat(target);
    if (existing != null) {
      if ((req.headers.value('overwrite') ?? 'T').toUpperCase() == 'F') {
        res.statusCode = HttpStatus.preconditionFailed;
        await res.close();
        return;
      }
      await backend.delete(target);
    }
    await backend.move(path, target);
    res.statusCode = existing == null ? HttpStatus.created : HttpStatus.noContent;
    await res.close();
  }

  Future<void> _lock(HttpRequest req) async {
    final res = req.response;
    await req.drain<void>();
    final id = 'opaquelocktoken:${Random().nextInt(1 << 30)}';
    final body = utf8.encode('<?xml version="1.0" encoding="utf-8"?>'
        '<D:prop xmlns:D="DAV:"><D:lockdiscovery><D:activelock>'
        '<D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope>'
        '<D:depth>0</D:depth><D:timeout>Second-3600</D:timeout>'
        '<D:locktoken><D:href>$id</D:href></D:locktoken>'
        '</D:activelock></D:lockdiscovery></D:prop>');
    res.statusCode = HttpStatus.ok;
    res.headers
      ..set('lock-token', '<$id>')
      ..contentType = ContentType('application', 'xml', charset: 'utf-8')
      ..contentLength = body.length;
    res.add(body);
    await res.close();
  }

  static String contentType(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    return switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'bmp' => 'image/bmp',
      'mp4' || 'm4v' => 'video/mp4',
      'mkv' => 'video/x-matroska',
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'avi' => 'video/x-msvideo',
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      'flac' => 'audio/flac',
      'pdf' => 'application/pdf',
      'txt' || 'md' || 'csv' => 'text/plain',
      'json' => 'application/json',
      'zip' => 'application/zip',
      _ => 'application/octet-stream',
    };
  }
}
