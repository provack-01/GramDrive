import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Turns EXIF text like "2019:05:12 10:11:12" into a time. Returns null for
/// the empty or impossible dates some cameras write.
DateTime? parseExifDate(String? text, {DateTime? now}) {
  if (text == null) return null;
  final m = RegExp(r'^\s*(\d{4}):(\d{2}):(\d{2})[ T](\d{2}):(\d{2}):(\d{2})').firstMatch(text);
  if (m == null) return null;
  final v = [for (var i = 1; i <= 6; i++) int.parse(m.group(i)!)];
  if (v[0] < 1990 || v[1] < 1 || v[1] > 12 || v[2] < 1 || v[2] > 31) return null;
  if (v[3] > 23 || v[4] > 59 || v[5] > 59) return null;
  final t = DateTime(v[0], v[1], v[2], v[3], v[4], v[5]);
  if (t.isAfter((now ?? DateTime.now()).add(const Duration(days: 2)))) return null;
  return t.toUtc();
}

/// The moment a JPEG picture was taken, from its own EXIF data. Only the
/// start of the file is read. Null if there is none.
Future<DateTime?> exifTakenAt(File file) async {
  final name = file.path.toLowerCase();
  if (!name.endsWith('.jpg') && !name.endsWith('.jpeg')) return null;
  try {
    final raf = await file.open();
    final Uint8List head;
    try {
      head = await raf.read(256 * 1024);
    } finally {
      await raf.close();
    }
    final exif = img.decodeJpgExif(head);
    if (exif == null) return null;
    return parseExifDate(exif.exifIfd.data[0x9003]?.toString()) ??
        parseExifDate(exif.exifIfd.data[0x9004]?.toString()) ??
        parseExifDate(exif.imageIfd.data[0x0132]?.toString());
  } catch (_) {
    return null;
  }
}
