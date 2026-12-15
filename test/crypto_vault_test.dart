import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/crypto/crypto_vault.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('gdtest'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<File> sample(int size) async {
    final f = File('${dir.path}/plain.bin');
    await f.writeAsBytes(Uint8List.fromList(
        List<int>.generate(size, (i) => (i * 31 + 7) & 0xff)));
    return f;
  }

  test('round trip across several chunks and parts', () async {
    final (vault, _) = await CryptoVault.create('correct horse battery');
    final size = cryptoChunk * 2 + 12345;
    final src = await sample(size);
    final salt = CryptoVault.newFileSalt();
    final out = BytesBuilder();
    for (var part = 0; part < 2; part++) {
      final start = part * (size ~/ 2);
      final length = part == 0 ? size ~/ 2 : size - start;
      final enc = File('${dir.path}/p$part.gde');
      await vault.encryptPart(
          source: src, start: start, length: length, partIndex: part,
          fileSalt: salt, out: enc);
      final dec = File('${dir.path}/d$part.bin');
      final sink = dec.openWrite();
      await vault.decryptPart(enc, sink);
      await sink.close();
      out.add(await dec.readAsBytes());
    }
    expect(out.toBytes(), await src.readAsBytes());
  });

  test('empty file works', () async {
    final (vault, _) = await CryptoVault.create('correct horse battery');
    final src = await sample(0);
    final enc = File('${dir.path}/e.gde');
    await vault.encryptPart(
        source: src, start: 0, length: 0, partIndex: 0,
        fileSalt: CryptoVault.newFileSalt(), out: enc);
    final sink = File('${dir.path}/e.bin').openWrite();
    expect(await vault.decryptPart(enc, sink), 0);
    await sink.close();
  });

  test('tampering and truncation are detected', () async {
    final (vault, _) = await CryptoVault.create('correct horse battery');
    final src = await sample(cryptoChunk * 2);
    final enc = File('${dir.path}/t.gde');
    await vault.encryptPart(
        source: src, start: 0, length: cryptoChunk * 2, partIndex: 0,
        fileSalt: CryptoVault.newFileSalt(), out: enc);
    final bytes = await enc.readAsBytes();

    final flipped = Uint8List.fromList(bytes)..[100] ^= 1;
    await File('${dir.path}/f.gde').writeAsBytes(flipped);
    final sinkX = File('${dir.path}/x').openWrite();
    await expectLater(vault.decryptPart(File('${dir.path}/f.gde'), sinkX),
        throwsA(isA<FormatException>()));
    await sinkX.close();

    await File('${dir.path}/c.gde')
        .writeAsBytes(bytes.sublist(0, 48 + cryptoChunk + 16));
    final sinkY = File('${dir.path}/y').openWrite();
    await expectLater(vault.decryptPart(File('${dir.path}/c.gde'), sinkY),
        throwsA(isA<FormatException>()));
    await sinkY.close();
  });

  test('passphrase and recovery key unlock, wrong ones do not', () async {
    final (vault, recovery) = await CryptoVault.create('correct horse battery');
    final a = await CryptoVault.unlockWithPassphrase(
        vault.bundle, 'correct horse battery');
    final b = await CryptoVault.unlockWithRecoveryKey(vault.bundle, recovery);
    expect(a.masterKeyBytes, vault.masterKeyBytes);
    expect(b.masterKeyBytes, vault.masterKeyBytes);
    expect(() => CryptoVault.unlockWithPassphrase(vault.bundle, 'nope nope nope'),
        throwsA(isA<WrongPassphrase>()));
    expect(() => CryptoVault.unlockWithRecoveryKey(vault.bundle, 'abc'),
        throwsA(isA<WrongPassphrase>()));
  });

  test('index blob round trip', () async {
    final (vault, _) = await CryptoVault.create('correct horse battery');
    final sealed = await vault.encryptBlob([1, 2, 3, 4]);
    expect(await vault.decryptBlob(sealed), [1, 2, 3, 4]);
  });

  test('chunks from the middle of a part decrypt on their own', () async {
    final (vault, _) = await CryptoVault.create('correct horse battery');
    final size = cryptoChunk * 3 + 777;
    final src = await sample(size);
    final salt = CryptoVault.newFileSalt();
    final enc = File('${dir.path}/r.gde');
    await vault.encryptPart(
        source: src, start: 0, length: size, partIndex: 2,
        fileSalt: salt, out: enc);
    final all = await enc.readAsBytes();
    final plain = await src.readAsBytes();

    // Chunks 1 and 2 only (not the first, not the short last one).
    final from = CryptoVault.sealedChunkOffset(1);
    final to = CryptoVault.sealedChunkOffset(3);
    final got = await vault.decryptChunks(
      fileSalt: salt, partIndex: 2, partLength: size, firstChunk: 1,
      sealed: Uint8List.sublistView(all, from, to),
    );
    expect(got, plain.sublist(cryptoChunk, cryptoChunk * 3));

    // The short last chunk, which is also the one that ends the file.
    final last = await vault.decryptChunks(
      fileSalt: salt, partIndex: 2, partLength: size, firstChunk: 3,
      sealed: Uint8List.sublistView(all, CryptoVault.sealedChunkOffset(3)),
    );
    expect(last, plain.sublist(cryptoChunk * 3));

    // Wrong chunk number or a flipped byte is refused.
    expect(
      () => vault.decryptChunks(
        fileSalt: salt, partIndex: 2, partLength: size, firstChunk: 2,
        sealed: Uint8List.sublistView(all, from, to),
      ),
      throwsA(isA<FormatException>()),
    );
  });
}
