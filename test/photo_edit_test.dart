import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/media/photo_edit.dart';
import 'package:image/image.dart' as img;

img.Image sample({int w = 40, int h = 20}) {
  final i = img.Image(width: w, height: h);
  img.fill(i, color: img.ColorRgb8(100, 120, 140));
  // A red corner, so flips and turns can be seen.
  for (var y = 0; y < 5; y++) {
    for (var x = 0; x < 5; x++) {
      i.setPixelRgb(x, y, 255, 0, 0);
    }
  }
  return i;
}

void main() {
  test('no change is no change', () {
    expect(const EditParams().isIdentity, isTrue);
    expect(const EditParams(quarterTurns: 1).isIdentity, isFalse);
    expect(const EditParams(brightness: 1.2).isIdentity, isFalse);
    final out = applyEdits(sample(), const EditParams());
    expect(out.width, 40);
    expect(out.height, 20);
    expect(out.getPixel(1, 1).r, 255);
  });

  test('a quarter turn swaps the sides and moves the corner', () {
    final out = applyEdits(sample(), const EditParams(quarterTurns: 1));
    expect(out.width, 20);
    expect(out.height, 40);
    // Turned clockwise, the top-left corner is now at the top-right.
    expect(out.getPixel(out.width - 2, 1).r, 255);
    expect(out.getPixel(1, 1).r, isNot(255));
  });

  test('flips move the corner to the other side', () {
    final h = applyEdits(sample(), const EditParams(flipHorizontal: true));
    expect(h.getPixel(h.width - 2, 1).r, 255);
    final v = applyEdits(sample(), const EditParams(flipVertical: true));
    expect(v.getPixel(1, v.height - 2).r, 255);
  });

  test('crops come from the middle and have the asked shape', () {
    final sq = applyEdits(sample(w: 40, h: 20), const EditParams(crop: CropShape.square));
    expect(sq.width, 20);
    expect(sq.height, 20);
    final wide = applyEdits(sample(w: 40, h: 40), const EditParams(crop: CropShape.sixteenNine));
    expect(wide.width, 40);
    expect((wide.width / wide.height - 16 / 9).abs(), lessThan(0.1));
    final tall = applyEdits(sample(w: 40, h: 20), const EditParams(crop: CropShape.nineSixteen));
    expect(tall.height, 20);
    expect(tall.width, lessThan(20));
  });

  test('brighter and darker change the picture the right way', () {
    final base = applyEdits(sample(), const EditParams()).getPixel(20, 15).r;
    final bright = applyEdits(sample(), const EditParams(brightness: 1.4)).getPixel(20, 15).r;
    final dark = applyEdits(sample(), const EditParams(brightness: 0.6)).getPixel(20, 15).r;
    expect(bright, greaterThan(base));
    expect(dark, lessThan(base));
    final grey = applyEdits(sample(), const EditParams(saturation: 0)).getPixel(20, 15);
    expect((grey.r - grey.b).abs(), lessThan(6));
  });

  test('a picture can be previewed and saved again, keeping its type', () async {
    final jpg = Uint8List.fromList(img.encodeJpg(sample(w: 2000, h: 1000)));
    final preview = makeEditPreview(jpg);
    expect(img.decodePng(preview)!.width, 1000);
    final shown = renderPreview((preview, const EditParams(quarterTurns: 1)));
    expect(img.decodeJpg(shown)!.height, 1000);
    final dir = Directory.systemTemp.createTempSync('gd_edit_');
    try {
      final input = File('${dir.path}/in.jpg')..writeAsBytesSync(jpg);
      await renderToFile(
        inPath: input.path,
        outPath: '${dir.path}/out.jpg',
        params: const EditParams(crop: CropShape.square),
        name: 'in.jpg',
      );
      final out = img.decodeJpg(File('${dir.path}/out.jpg').readAsBytesSync())!;
      expect(out.width, out.height);
      await renderToFile(
        inPath: input.path,
        outPath: '${dir.path}/out.png',
        params: const EditParams(),
        name: 'pic.png',
      );
      expect(img.decodePng(File('${dir.path}/out.png').readAsBytesSync()), isNotNull);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  test('which pictures can be edited', () {
    expect(canEdit('a.JPG'), isTrue);
    expect(canEdit('a.png'), isTrue);
    expect(canEdit('a.heic'), isFalse);
    expect(canEdit('a.mp4'), isFalse);
  });
}
