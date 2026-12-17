import 'dart:convert';
import 'dart:io';

/// True when [latest] is a newer version than [current]. Both look like
/// "1.2.3" or "v1.2.3+4"; anything that cannot be read is not newer.
bool isNewerVersion(String current, String latest) {
  List<int>? parse(String v) {
    final m = RegExp(r'(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(v);
    if (m == null) return null;
    return [for (var i = 1; i <= 3; i++) int.tryParse(m.group(i) ?? '0') ?? 0];
  }

  final a = parse(current), b = parse(latest);
  if (a == null || b == null) return false;
  for (var i = 0; i < 3; i++) {
    if (b[i] != a[i]) return b[i] > a[i];
  }
  return false;
}

class UpdateInfo {
  UpdateInfo({required this.available, required this.version, this.url, this.notes = ''});
  final bool available;
  final String version;
  final String? url;
  final String notes;
}

/// Asks GitHub whether a newer release exists. Only when the owner presses the
/// button: nothing is sent except the request itself, and no one is told who
/// asked.
Future<UpdateInfo> checkForUpdate(String current) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  try {
    final req = await client.getUrl(
        Uri.parse('https://api.github.com/repos/provack-01/GramDrive/releases/latest'));
    req.headers.set('Accept', 'application/vnd.github+json');
    req.headers.set('User-Agent', 'GramDrive');
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode == 404) return UpdateInfo(available: false, version: current);
    if (res.statusCode != 200) throw HttpException('GitHub answered ${res.statusCode}');
    final j = jsonDecode(body) as Map<String, dynamic>;
    final tag = '${j['tag_name'] ?? ''}';
    return UpdateInfo(
      available: isNewerVersion(current, tag),
      version: tag.isEmpty ? current : tag,
      url: j['html_url'] as String?,
      notes: '${j['body'] ?? ''}',
    );
  } finally {
    client.close();
  }
}
