import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:handy_tdlib/client.dart';

/// Name of the TDLib shared library on this platform.
String get tdLibraryName {
  if (Platform.isWindows) return 'tdjson.dll';
  if (Platform.isMacOS) return 'libtdjson.dylib';
  return 'libtdjson.so';
}

/// Runs in its own isolate: TDLib's receive call blocks, so it must stay off
/// the UI thread. Every JSON string it gets is forwarded as is.
void _receiverMain(SendPort out) {
  TdPlugin.initialize(tdLibraryName);
  final td = TdPlugin.instance;
  while (true) {
    final message = td.tdReceive(1.0);
    if (message != null) out.send(message);
  }
}

class TdError implements Exception {
  TdError(this.code, this.message);
  final int code;
  final String message;
  @override
  String toString() => 'TdError($code): $message';
}

/// One TDLib client: one Telegram account with its own database and session.
class TdClient {
  TdClient._(this.id);
  final int id;
  final _pending = <String, Completer<Map<String, dynamic>>>{};
  final _updates = StreamController<Map<String, dynamic>>.broadcast();
  int _counter = 0;

  Stream<Map<String, dynamic>> get updates => _updates.stream;

  /// Sends a TDLib request and completes with its response.
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) {
    final extra = '${++_counter}';
    final completer = Completer<Map<String, dynamic>>();
    _pending[extra] = completer;
    TdPlugin.instance.tdSend(id, jsonEncode({...request, '@extra': extra}));
    return completer.future;
  }

  void _handle(Map<String, dynamic> json) {
    final extra = json['@extra'] as String?;
    final waiting = extra == null ? null : _pending.remove(extra);
    if (waiting == null) {
      _updates.add(json);
    } else if (json['@type'] == 'error') {
      waiting.completeError(
        TdError(json['code'] as int? ?? 0, '${json['message']}'),
      );
    } else {
      waiting.complete(json);
    }
  }
}

/// Owns the TDLib library and routes its output to the right client.
class TdService {
  TdService._();
  static final TdService instance = TdService._();

  final _clients = <int, TdClient>{};
  Isolate? _receiver;
  ReceivePort? _port;

  Future<void> start() async {
    if (_receiver != null) return;
    await TdPlugin.initialize(tdLibraryName);
    // Keep TDLib's own log quiet; it can contain account details.
    TdPlugin.instance.tdExecute(
      jsonEncode({'@type': 'setLogVerbosityLevel', 'new_verbosity_level': 1}),
    );
    final port = ReceivePort();
    _port = port;
    port.listen((message) {
      final json = jsonDecode(message as String) as Map<String, dynamic>;
      _clients[json['@client_id'] as int?]?._handle(json);
    });
    _receiver = await Isolate.spawn(_receiverMain, port.sendPort);
  }

  TdClient createClient() {
    final client = TdClient._(TdPlugin.instance.tdCreateClientId());
    _clients[client.id] = client;
    // TDLib only starts a client once it has been sent a first request.
    TdPlugin.instance.tdSend(
      client.id,
      jsonEncode({'@type': 'getOption', 'name': 'version'}),
    );
    return client;
  }

  void dispose() {
    _receiver?.kill(priority: Isolate.immediate);
    _receiver = null;
    _port?.close();
  }
}
