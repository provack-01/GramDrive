import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/import/exif_date.dart';
import 'package:image/image.dart' as img;

void main() {
  test('reads good dates and refuses nonsense', () {
    expect(parseExifDate('2019:05:12 10:11:12'), DateTime(2019, 5, 12, 10, 11, 12).toUtc());
    expect(parseExifDate('0000:00:00 00:00:00'), isNull);
    expect(parseExifDate('2019:13:12 10:11:12'), isNull);
    expect(parseExifDate('3099:01:01 00:00:00'), isNull);
    expect(parseExifDate(null), isNull);
    expect(parseExifDate('yesterday'), isNull);
  });

  test('finds the date inside a real JPEG', () async {
    final image = img.Image(width: 4, height: 4);
    image.exif.exifIfd.data[0x9003] = img.IfdValueAscii('2018:07:04 09:30:00');
    final bytes = Uint8List.fromList(img.encodeJpg(image));
    final dir = Directory.systemTemp.createTempSync('gd_exif_');
    try {
      final f = File('${dir.path}/pic.jpg')..writeAsBytesSync(bytes);
      expect(await exifTakenAt(f), DateTime(2018, 7, 4, 9, 30).toUtc());
      final plain = File('${dir.path}/plain.jpg')
        ..writeAsBytesSync(img.encodeJpg(img.Image(width: 4, height: 4)));
      expect(await exifTakenAt(plain), isNull);
      final other = File('${dir.path}/x.png')..writeAsBytesSync(bytes);
      expect(await exifTakenAt(other), isNull);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
