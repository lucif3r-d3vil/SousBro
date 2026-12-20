/// Share-link cleanup and video-link detection. Port of `detect_platform` / `clean_share_url`
/// in the Python server's sousbro/importers/video.py, plus common tracking params on every link.
library;

enum VideoPlatform {
  youtube('YouTube'),
  instagram('Instagram'),
  tiktok('TikTok'),
  facebook('Facebook');

  const VideoPlatform(this.label);
  final String label;
}

final Map<VideoPlatform, (List<String>, RegExp)> _platforms = {
  VideoPlatform.youtube: (['youtube.com', 'youtu.be', 'youtube-nocookie.com'], RegExp(r'^/(watch|shorts/|live/|embed/|v/)')),
  VideoPlatform.instagram: (['instagram.com'], RegExp(r'^/(?:[\w.]+/)?(reels?|p|tv)/[\w-]+')),
  VideoPlatform.tiktok: (['tiktok.com'], RegExp(r'/video/\d+|^/t/')),
  VideoPlatform.facebook: (['facebook.com', 'fb.watch'], RegExp(r'/videos?/|^/reels?/|^/watch|^/share/[rv]/')),
};
const _shortlinkHosts = {'youtu.be', 'fb.watch', 'vm.tiktok.com', 'vt.tiktok.com'};

/// Query params worth keeping on video share links. Everything else (?igsh=, ?si=, ?_t=...) is
/// tracking and is dropped, so the stored source_url is clean. Facebook links keep their params
/// (minus the common trackers below), as the original Python server did.
const _keepParams = {
  VideoPlatform.youtube: {'v', 't'},
  VideoPlatform.instagram: <String>{},
  VideoPlatform.tiktok: <String>{},
};

/// Tracking params dropped from every link (web pages included).
const _trackingParams = {
  'fbclid', 'gclid', 'dclid', 'gbraid', 'wbraid', 'msclkid', 'yclid', 'twclid', 'ttclid', //
  'mc_cid', 'mc_eid', 'igsh', 'igshid', '_ga', '_gl',
};

bool _isTracking(String name) => name.startsWith('utm_') || _trackingParams.contains(name);

/// The video platform for links we route to the video importer, else null.
VideoPlatform? detectVideoPlatform(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) return null;
  final host = uri.host.toLowerCase();
  for (final MapEntry(key: platform, value: (domains, pathRe)) in _platforms.entries) {
    if (domains.any((d) => host == d || host.endsWith('.$d'))) {
      if (_shortlinkHosts.contains(host)) return platform;
      return pathRe.hasMatch(uri.path.isEmpty ? '/' : uri.path) ? platform : null;
    }
  }
  return null;
}

/// Strips tracking params. Video links (YouTube, Instagram, TikTok) keep only meaningful params
/// and lose their fragment. The original encoding of kept params is preserved.
String cleanShareUrl(String url) {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) return trimmed;
  final keep = _keepParams[detectVideoPlatform(trimmed)];
  bool kept(String pair) {
    final name = Uri.decodeQueryComponent(pair.split('=').first);
    return keep != null ? keep.contains(name) : !_isTracking(name);
  }

  final query = uri.query.split('&').where((p) => p.isNotEmpty && kept(p)).join('&');
  final base = trimmed.split(RegExp('[?#]')).first;
  final fragment = (keep == null && uri.hasFragment) ? '#${uri.fragment}' : '';
  return '$base${query.isEmpty ? '' : '?$query'}$fragment';
}
