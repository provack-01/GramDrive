import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// A crop to a shape, taken from the middle of the picture.
enum CropShape {
  original(null, 'Original'),
  square(1.0, '1:1'),
  fourThree(4 / 3, '4:3'),
  threeFour(3 / 4, '3:4'),
  sixteenNine(16 / 9, '16:9'),
  nineSixteen(9 / 16, '9:16');

  const CropShape(this.ratio, this.label);

  /// Width divided by height, or null to keep the picture's own.
  final double? ratio;
  final String label;
}

/// What to do to a picture.
class EditParams {
  const EditParams({
    this.quarterTurns = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    this.crop = CropShape.original,
    this.brightness = 1.0,
    this.contrast = 1.0,
    this.saturation = 1.0,
  });

  /// Clockwise quarter turns (0 to 3).
  final int quarterTurns;
  final bool flipHorizontal;
  final bool flipVertical;
  final CropShape crop;

  /// 1.0 leaves it as it is.
  final double brightness;
  final double contrast;
  final double saturation;

  bool get isIdentity =>
      quarterTurns % 4 == 0 &&
      !flipHorizontal &&
      !flipVertical &&
      crop == CropShape.original &&
      brightness == 1.0 &&
      contrast == 1.0 &&
      saturation == 1.0;

  EditParams copyWith({
    int? quarterTurns,
    bool? flipHorizontal,
    bool? flipVertical,
    CropShape? crop,
    double? brightness,
    double? contrast,
    double? saturation,
  }) =>
      EditParams(
        quarterTurns: (quarterTurns ?? this.quarterTurns) % 4,
        flipHorizontal: flipHorizontal ?? this.flipHorizontal,
        flipVertical: flipVertical ?? this.flipVertical,
        crop: crop ?? this.crop,
        brightness: brightness ?? this.brightness,
        contrast: contrast ?? this.contrast,
        saturation: saturation ?? this.saturation,
      );
}

/// Pictures that can be edited here.
bool canEdit(String name) {
  final n = name.toLowerCase();
  return n.endsWith('.jpg') || n.endsWith('.jpeg') || n.endsWith('.png');
}

/// The edited picture. The camera's own "rotated" mark is applied first, so a
/// photo that looks upright stays upright.
img.Image applyEdits(img.Image source, EditParams p) {
  var image = img.bakeOrientation(source);
  if (p.quarterTurns % 4 != 0) {
    image = img.copyRotate(image, angle: 90.0 * (p.quarterTurns % 4));
  }
  if (p.flipHorizontal) image = img.flipHorizontal(image);
  if (p.flipVertical) image = img.flipVertical(image);
  final ratio = p.crop.ratio;
  if (ratio != null) {
    final current = image.width / image.height;
    int w = image.width, h = image.height;
    if (current > ratio) {
      w = (image.height * ratio).round().clamp(1, image.width);
    } else {
      h = (image.width / ratio).round().clamp(1, image.height);
    }
    image = img.copyCrop(image,
        x: (image.width - w) ~/ 2, y: (image.height - h) ~/ 2, width: w, height: h);
  }
  if (p.brightness != 1.0 || p.contrast != 1.0 || p.saturation != 1.0) {
    image = img.adjustColor(
      image,
      brightness: p.brightness,
      contrast: p.contrast,
      saturation: p.saturation,
    );
  }
  return image;
}

Uint8List _encode(img.Image image, String name, int quality) {
  final png = name.toLowerCase().endsWith('.png');
  return png ? Uint8List.fromList(img.encodePng(image)) : Uint8List.fromList(img.encodeJpg(image, quality: quality));
}

/// A small copy to edit quickly while the owner moves the sliders.
Uint8List makeEditPreview(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw const FormatException('This picture cannot be read');
  var image = img.bakeOrientation(decoded);
  const longest = 1000;
  if (image.width > longest || image.height > longest) {
    image = image.width >= image.height
        ? img.copyResize(image, width: longest)
        : img.copyResize(image, height: longest);
  }
  return Uint8List.fromList(img.encodePng(image));
}

/// Applies [p] to the small copy and returns a picture to show.
Uint8List renderPreview((Uint8List, EditParams) args) {
  final image = img.decodePng(args.$1)!;
  return Uint8List.fromList(img.encodeJpg(applyEdits(image, args.$2), quality: 85));
}

/// Applies [p] to the full picture on disk and writes the result to [outPath].
Future<void> renderToFile({
  required String inPath,
  required String outPath,
  required EditParams params,
  required String name,
}) async {
  final bytes = await File(inPath).readAsBytes();
  final out = await compute(_renderFull, (bytes, params, name));
  await File(outPath).writeAsBytes(out);
}

Uint8List _renderFull((Uint8List, EditParams, String) a) {
  final decoded = img.decodeImage(a.$1);
  if (decoded == null) throw const FormatException('This picture cannot be read');
  return _encode(applyEdits(decoded, a.$2), a.$3, 92);
}
