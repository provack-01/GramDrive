import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gramdrive/drive/doc_kinds.dart';

void main() {
  test('what opens inside the app', () {
    expect(docKindOf('Report.PDF'), DocKind.pdf);
    expect(docKindOf('song.mp3'), DocKind.audio);
    expect(docKindOf('notes.md'), DocKind.text);
    expect(docKindOf('data.CSV'), DocKind.text);
    expect(docKindOf('archive.zip'), isNull);
    expect(docKindOf('noextension'), isNull);
  });

  test('text is shown whole when small, and cut when huge', () {
    final small = textPreview(utf8.encode('hello'));
    expect(small.text, 'hello');
    expect(small.cut, isFalse);
    final big = textPreview(List.filled(5000, 65), limit: 1000);
    expect(big.text.length, 1000);
    expect(big.cut, isTrue);
  });

  test('a byte order mark, a cut character and bad bytes cause no error', () {
    expect(textPreview([0xEF, 0xBB, 0xBF, ...utf8.encode('hi')]).text, 'hi');
    final euro = utf8.encode('€€€');
    expect(() => textPreview(euro, limit: 4), returnsNormally);
    expect(() => textPreview([0xFF, 0xFE, 0x41]), returnsNormally);
  });
}
