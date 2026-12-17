import 'timeline.dart';

/// How new uploads are filed into Year/Month folders.
enum AutoFileMode { off, media, all }

AutoFileMode autoFileModeOf(String? saved) => AutoFileMode.values.firstWhere(
      (m) => m.name == saved,
      orElse: () => AutoFileMode.off,
    );

/// The folder a new upload goes to. With filing on it is the folder the
/// owner uploaded to, plus "2026/03 March" from the file's date. Returns
/// [into] unchanged when filing is off, or does not apply to this file.
String folderForUpload({
  required AutoFileMode mode,
  required bool isMedia,
  required DateTime? taken,
  required String into,
}) {
  final base = into.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).join('/');
  if (mode == AutoFileMode.off || taken == null) return base;
  if (mode == AutoFileMode.media && !isMedia) return base;
  final month = yearMonthFolder(taken.toLocal());
  return base.isEmpty ? month : '$base/$month';
}
