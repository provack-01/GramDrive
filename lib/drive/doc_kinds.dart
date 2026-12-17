import 'dart:convert';

/// How a file that is not a picture or video can be opened inside the app.
enum DocKind { text, audio, pdf }

const _text = {
  'txt', 'md', 'log', 'json', 'csv', 'tsv', 'xml', 'yaml', 'yml', 'ini', 'conf',
  'cfg', 'srt', 'vtt', 'tex', 'bat', 'sh', 'py', 'dart', 'js', 'ts', 'html',
  'htm', 'css', 'java', 'kt', 'c', 'cpp', 'h', 'sql',
};
const _audio = {'mp3', 'm4a', 'aac', 'flac', 'wav', 'ogg', 'opus', 'wma', 'amr'};

DocKind? docKindOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  final ext = name.substring(dot + 1).toLowerCase();
  if (ext == 'pdf') return DocKind.pdf;
  if (_audio.contains(ext)) return DocKind.audio;
  if (_text.contains(ext)) return DocKind.text;
  return null;
}

/// The part of a text file shown on screen. Very large files are cut so the
/// screen stays quick, and the owner is told. A cut in the middle of a
/// character, a byte order mark, or damaged bytes never cause an error.
({String text, bool cut}) textPreview(List<int> bytes, {int limit = 1024 * 1024}) {
  final cut = bytes.length > limit;
  var data = cut ? bytes.sublist(0, limit) : bytes;
  if (data.length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF) {
    data = data.sublist(3);
  }
  return (text: utf8.decode(data, allowMalformed: true), cut: cut);
}
