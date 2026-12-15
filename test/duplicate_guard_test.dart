import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/drive_controller.dart';
import 'package:gramdrive/drive/drive_state.dart';

void main() {
  String caption(String id, int part, {bool encrypted = false}) => jsonEncode(
        encrypted
            ? {'gd': 1, 'id': id, 'i': part, 'c': 3, 'e': 1}
            : {'gd': 1, 'id': id, 'n': 'a.jpg', 'i': part, 'c': 3, 's': 10},
      );

  test('a part is recognised by its file id and part number', () {
    // Part 0 is written as "i: 1".
    expect(captionIsPart(caption('42', 1), '42', 0), isTrue);
    expect(captionIsPart(caption('42', 3), '42', 2), isTrue);
    expect(captionIsPart(caption('42', 1, encrypted: true), '42', 0), isTrue);
  });

  test('other files, other parts and other messages are not mistaken for it', () {
    expect(captionIsPart(caption('42', 2), '42', 0), isFalse); // other part
    expect(captionIsPart(caption('43', 1), '42', 0), isFalse); // other file
    expect(captionIsPart('gdindex2', '42', 0), isFalse); // the index
    expect(captionIsPart('hello', '42', 0), isFalse);
    expect(captionIsPart('', '42', 0), isFalse);
    expect(captionIsPart(null, '42', 0), isFalse);
    expect(captionIsPart('{"gd":2,"id":"42","i":1}', '42', 0), isFalse);
  });

  test('the interrupted-part markers survive a save and load', () {
    final e = DriveEntry(
      id: '1', name: 'a', folder: '', size: 1, sha256: 'x', parts: 3,
      uploadedAt: '2026-01-01T00:00:00Z',
    )
      ..inFlightVault = 1
      ..inFlightMirror = 2;
    final back = DriveEntry.fromJson(jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>);
    expect(back.inFlightVault, 1);
    expect(back.inFlightMirror, 2);
    final clean = DriveEntry.fromJson(
        jsonDecode(jsonEncode(DriveEntry(
      id: '2', name: 'b', folder: '', size: 1, sha256: 'x', parts: 1,
      uploadedAt: '2026-01-01T00:00:00Z',
    ).toJson())) as Map<String, dynamic>);
    expect(clean.inFlightVault, isNull);
    expect(clean.inFlightMirror, isNull);
  });
}
