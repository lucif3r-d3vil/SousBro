import 'version.dart';

class ReleaseAsset {
  const ReleaseAsset({required this.name, required this.url, required this.size});
  final String name;
  final String url; // browser_download_url
  final int size;
}

class Release {
  const Release({
    required this.tag,
    required this.version,
    required this.name,
    required this.notes,
    required this.prerelease,
    required this.assets,
  });
  final String tag;
  final AppVersion version;
  final String name;
  final String notes; // Markdown, shown as plain text
  final bool prerelease;
  final List<ReleaseAsset> assets;
}

/// GitHub's releases JSON (pre-releases included, drafts and odd tags skipped).
List<Release> parseReleases(Object? json) => [
  if (json is List)
    for (final r in json.whereType<Map<String, dynamic>>())
      if (r['draft'] != true)
        if (AppVersion.tryParse(r['tag_name'] as String? ?? '') case final v?)
          Release(
            tag: r['tag_name'] as String,
            version: v,
            name: (r['name'] as String?)?.trim().isNotEmpty == true ? r['name'] as String : r['tag_name'] as String,
            notes: r['body'] as String? ?? '',
            prerelease: r['prerelease'] == true,
            assets: [
              for (final a in (r['assets'] as List? ?? const []).whereType<Map<String, dynamic>>())
                if (a['name'] is String && a['browser_download_url'] is String)
                  ReleaseAsset(
                    name: a['name'] as String,
                    url: a['browser_download_url'] as String,
                    size: (a['size'] as num?)?.toInt() ?? 0,
                  ),
            ],
          ),
];

/// The newest release above [installed], or null when the app is up to date.
Release? newestUpdate(Iterable<Release> releases, AppVersion installed) {
  Release? best;
  for (final r in releases) {
    if (r.version > installed && (best == null || r.version > best.version)) best = r;
  }
  return best;
}

/// The ABIs SousBro ships split APKs for.
const supportedAbis = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];

/// The APK for the device, trying its ABIs in Android's order of preference.
ReleaseAsset? pickApk(List<ReleaseAsset> assets, List<String> deviceAbis) {
  for (final abi in deviceAbis) {
    if (!supportedAbis.contains(abi)) continue;
    for (final a in assets) {
      final n = a.name.toLowerCase();
      if (n.endsWith('.apk') && !n.contains('debug') && RegExp('(^|[-_])${RegExp.escape(abi)}([-_.])').hasMatch(n)) {
        return a;
      }
    }
  }
  return null;
}

const checksumsAsset = 'SHA256SUMS.txt';

/// `sha256sum` output (`<64 hex>  <name>`, or ` *<name>` in binary mode), by file name.
Map<String, String> parseSha256Sums(String text) => {
  for (final line in text.split('\n'))
    if (RegExp(r'^([0-9a-fA-F]{64}) [ *](.+)$').firstMatch(line.trim()) case final m?)
      m[2]!.trim(): m[1]!.toLowerCase(),
};
