import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/jpeg_size.dart';
import 'package:image/image.dart' as img;

void main() {
  test('reads the size of a JPEG without decoding it', () {
    for (final (w, h) in [(40, 20), (17, 90), (320, 213)]) {
      final bytes = Uint8List.fromList(img.encodeJpg(img.Image(width: w, height: h)));
      expect(jpegSize(bytes), (w, h));
    }
  });

  test('anything else gives null', () {
    expect(jpegSize(Uint8List.fromList([1, 2, 3])), isNull);
    expect(jpegSize(Uint8List(0)), isNull);
  });
}
