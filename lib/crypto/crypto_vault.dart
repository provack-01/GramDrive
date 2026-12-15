import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Plain text size of one encrypted chunk.
const cryptoChunk = 1024 * 1024;
const _tagLength = 16;
const _magic = 'GDE1';

class WrongPassphrase implements Exception {
  @override
  String toString() => 'Wrong passphrase or recovery key';
}

/// Holds the master key and does all encryption for GramDrive.
///
/// * One random 256-bit master key protects everything.
/// * The master key is stored only in wrapped form: once wrapped with a key
///   made from your passphrase (Argon2id) and once wrapped with a random
///   recovery key. Either one can unlock it.
/// * Every file gets its own key (HKDF of the master key and a random salt).
/// * Files are cut into 1 MiB chunks, each sealed with XChaCha20-Poly1305.
///   The chunk number and a "last chunk" flag are authenticated, so reordering
///   or truncating a file is detected.
class CryptoVault {
  CryptoVault._(this._master, this.bundle);

  final Uint8List _master;

  /// Wrapped keys and key-derivation settings. Safe to store and to upload.
  final Map<String, dynamic> bundle;

  static final _aead = Xchacha20.poly1305Aead();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  Uint8List get masterKeyBytes => Uint8List.fromList(_master);

  // ---- Creating and unlocking -------------------------------------------

  static Uint8List _random(int n) {
    final r = Random.secure();
    return Uint8List.fromList(List<int>.generate(n, (_) => r.nextInt(256)));
  }

  static Future<SecretKey> _passphraseKey(
    String passphrase,
    Map<String, dynamic> kdf,
  ) {
    final argon = Argon2id(
      parallelism: kdf['p'] as int,
      memory: kdf['m'] as int,
      iterations: kdf['t'] as int,
      hashLength: 32,
    );
    return argon.deriveKeyFromPassword(
      password: passphrase,
      nonce: base64.decode(kdf['salt'] as String),
    );
  }

  static Future<SecretKey> _recoveryKey(Uint8List recovery) =>
      _hkdf.deriveKey(
        secretKey: SecretKey(recovery),
        nonce: const [],
        info: utf8.encode('gramdrive-recovery-v1'),
      );

  static Future<Map<String, String>> _wrap(
    Uint8List master,
    SecretKey kek,
  ) async {
    final nonce = _random(24);
    final box = await _aead.encrypt(
      master,
      secretKey: kek,
      nonce: nonce,
      aad: utf8.encode('gramdrive-wrap'),
    );
    return {
      'n': base64.encode(nonce),
      'c': base64.encode(box.cipherText),
      't': base64.encode(box.mac.bytes),
    };
  }

  static Future<Uint8List?> _unwrap(
    Map<String, dynamic> wrapped,
    SecretKey kek,
  ) async {
    try {
      final box = SecretBox(
        base64.decode(wrapped['c'] as String),
        nonce: base64.decode(wrapped['n'] as String),
        mac: Mac(base64.decode(wrapped['t'] as String)),
      );
      final clear = await _aead.decrypt(
        box,
        secretKey: kek,
        aad: utf8.encode('gramdrive-wrap'),
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      return null;
    }
  }

  /// Makes a new master key. Returns the vault and the recovery key, which
  /// must be shown to the user once and stored offline.
  static Future<(CryptoVault, String)> create(String passphrase) async {
    final master = _random(32);
    final recovery = _random(32);
    final kdf = {
      'alg': 'argon2id',
      'salt': base64.encode(_random(16)),
      'm': 32768, // KiB, so 32 MiB
      't': 3,
      'p': 1,
    };
    final bundle = <String, dynamic>{
      'v': 1,
      'kdf': kdf,
      'wrapPass': await _wrap(master, await _passphraseKey(passphrase, kdf)),
      'wrapRecovery': await _wrap(master, await _recoveryKey(recovery)),
    };
    return (CryptoVault._(master, bundle), formatRecoveryKey(recovery));
  }

  static Future<CryptoVault> unlockWithPassphrase(
    Map<String, dynamic> bundle,
    String passphrase,
  ) async {
    final kek = await _passphraseKey(
      passphrase,
      bundle['kdf'] as Map<String, dynamic>,
    );
    final master = await _unwrap(bundle['wrapPass'] as Map<String, dynamic>, kek);
    if (master == null) throw WrongPassphrase();
    return CryptoVault._(master, bundle);
  }

  static Future<CryptoVault> unlockWithRecoveryKey(
    Map<String, dynamic> bundle,
    String recoveryKey,
  ) async {
    final bytes = parseRecoveryKey(recoveryKey);
    if (bytes == null) throw WrongPassphrase();
    final master = await _unwrap(
      bundle['wrapRecovery'] as Map<String, dynamic>,
      await _recoveryKey(bytes),
    );
    if (master == null) throw WrongPassphrase();
    return CryptoVault._(master, bundle);
  }

  /// For a master key remembered in this device's secure storage.
  static CryptoVault fromMasterKey(
    Map<String, dynamic> bundle,
    Uint8List master,
  ) =>
      CryptoVault._(master, bundle);

  static String formatRecoveryKey(Uint8List bytes) {
    final hex = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return [for (var i = 0; i < hex.length; i += 8) hex.substring(i, i + 8)]
        .join('-');
  }

  static Uint8List? parseRecoveryKey(String text) {
    final hex = text.replaceAll(RegExp(r'[\s-]'), '');
    if (hex.length != 64 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(hex)) {
      return null;
    }
    return Uint8List.fromList([
      for (var i = 0; i < 64; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
  }

  // ---- Files -------------------------------------------------------------

  static Uint8List newFileSalt() => _random(32);

  Future<SecretKey> _fileKey(Uint8List salt) => _hkdf.deriveKey(
        secretKey: SecretKey(_master),
        nonce: salt,
        info: utf8.encode('gramdrive-file-v1'),
      );

  static Uint8List _u64(int v) =>
      (ByteData(8)..setUint64(0, v)).buffer.asUint8List();

  static Uint8List _u32(int v) =>
      (ByteData(4)..setUint32(0, v)).buffer.asUint8List();

  static Uint8List _nonce(int counter) {
    final n = Uint8List(24);
    n.setRange(0, 8, _u64(counter));
    return n;
  }

  static Uint8List _aad(Uint8List header, int counter, bool last) =>
      Uint8List.fromList([...header, ..._u64(counter), last ? 1 : 0]);

  /// Encrypts [length] bytes of [source] starting at [start] into [out].
  /// A part is a stand-alone file: it can be decrypted without the others.
  Future<void> encryptPart({
    required File source,
    required int start,
    required int length,
    required int partIndex,
    required Uint8List fileSalt,
    required File out,
  }) async {
    final key = await _fileKey(fileSalt);
    final header = Uint8List.fromList([
      ...utf8.encode(_magic),
      ...fileSalt,
      ..._u32(partIndex),
      ..._u64(length),
    ]);
    final reader = await source.open();
    final writer = await out.open(mode: FileMode.write);
    try {
      await writer.writeFrom(header);
      await reader.setPosition(start);
      var left = length;
      var index = 0;
      do {
        final n = min(cryptoChunk, left);
        final data = await reader.read(n);
        if (data.length != n) {
          throw const FileSystemException('File changed while encrypting');
        }
        final last = left - n == 0;
        final counter = (partIndex << 24) + index;
        final box = await _aead.encrypt(
          data,
          secretKey: key,
          nonce: _nonce(counter),
          aad: _aad(header, counter, last),
        );
        await writer.writeFrom(box.cipherText);
        await writer.writeFrom(box.mac.bytes);
        left -= n;
        index++;
      } while (left > 0);
    } finally {
      await reader.close();
      await writer.close();
    }
  }

  /// Where chunk [index] starts inside an encrypted part file.
  static int sealedChunkOffset(int index) =>
      48 + index * (cryptoChunk + _tagLength);

  /// Number of chunks in a part holding [partLength] bytes.
  static int chunkCount(int partLength) =>
      partLength == 0 ? 1 : (partLength + cryptoChunk - 1) ~/ cryptoChunk;

  /// Decrypts chunks of a part starting at [firstChunk], given exactly the
  /// bytes of those chunks from the encrypted part file (not the header).
  /// This is what lets a video start playing, or a picture open, before the
  /// whole file has arrived. Every chunk is checked on its own.
  Future<Uint8List> decryptChunks({
    required Uint8List fileSalt,
    required int partIndex,
    required int partLength,
    required int firstChunk,
    required Uint8List sealed,
  }) async {
    final header = Uint8List.fromList([
      ...utf8.encode(_magic),
      ...fileSalt,
      ..._u32(partIndex),
      ..._u64(partLength),
    ]);
    final key = await _fileKey(fileSalt);
    final total = chunkCount(partLength);
    final out = BytesBuilder(copy: false);
    var position = 0;
    var index = firstChunk;
    while (position < sealed.length) {
      final n = min(cryptoChunk, partLength - index * cryptoChunk);
      if (n < 0 || index >= total) {
        throw const FormatException('Chunk is outside the part');
      }
      if (position + n + _tagLength > sealed.length) {
        throw const FormatException('Encrypted data is truncated');
      }
      final counter = (partIndex << 24) + index;
      try {
        out.add(await _aead.decrypt(
          SecretBox(
            Uint8List.sublistView(sealed, position, position + n),
            nonce: _nonce(counter),
            mac: Mac(Uint8List.sublistView(
                sealed, position + n, position + n + _tagLength)),
          ),
          secretKey: key,
          aad: _aad(header, counter, index == total - 1),
        ));
      } on SecretBoxAuthenticationError {
        throw const FormatException('Data is damaged or was tampered with');
      }
      position += n + _tagLength;
      index++;
    }
    return out.takeBytes();
  }

  /// Decrypts one part into [sink]. Returns the number of bytes written.
  Future<int> decryptPart(File encrypted, IOSink sink) async {
    final reader = await encrypted.open();
    try {
      final header = await reader.read(4 + 32 + 4 + 8);
      if (header.length != 48 || utf8.decode(header.sublist(0, 4)) != _magic) {
        throw const FormatException('Not a GramDrive encrypted part');
      }
      final view = ByteData.sublistView(header);
      final salt = Uint8List.fromList(header.sublist(4, 36));
      final partIndex = view.getUint32(36);
      final length = view.getUint64(40);
      final key = await _fileKey(salt);
      var left = length;
      var index = 0;
      do {
        final n = min(cryptoChunk, left);
        final sealed = await reader.read(n + _tagLength);
        if (sealed.length != n + _tagLength) {
          throw const FormatException('Encrypted part is truncated');
        }
        final last = left - n == 0;
        final counter = (partIndex << 24) + index;
        final List<int> clear;
        try {
          clear = await _aead.decrypt(
            SecretBox(
              sealed.sublist(0, n),
              nonce: _nonce(counter),
              mac: Mac(sealed.sublist(n)),
            ),
            secretKey: key,
            aad: _aad(Uint8List.fromList(header), counter, last),
          );
        } on SecretBoxAuthenticationError {
          throw const FormatException('Data is damaged or was tampered with');
        }
        sink.add(clear);
        left -= n;
        index++;
      } while (left > 0);
      return length;
    } finally {
      await reader.close();
    }
  }

  // ---- Small blobs (the index) -------------------------------------------

  Future<SecretKey> _indexKey() => _hkdf.deriveKey(
        secretKey: SecretKey(_master),
        nonce: const [],
        info: utf8.encode('gramdrive-index-v1'),
      );

  Future<Uint8List> encryptBlob(List<int> data) async {
    final nonce = _random(24);
    final box = await _aead.encrypt(
      data,
      secretKey: await _indexKey(),
      nonce: nonce,
      aad: utf8.encode('gramdrive-index'),
    );
    return Uint8List.fromList([...nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  Future<Uint8List> decryptBlob(Uint8List sealed) async {
    final clear = await _aead.decrypt(
      SecretBox(
        sealed.sublist(24, sealed.length - _tagLength),
        nonce: sealed.sublist(0, 24),
        mac: Mac(sealed.sublist(sealed.length - _tagLength)),
      ),
      secretKey: await _indexKey(),
      aad: utf8.encode('gramdrive-index'),
    );
    return Uint8List.fromList(clear);
  }
}
