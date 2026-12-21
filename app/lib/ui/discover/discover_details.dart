import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../discover/discover_queries.dart';
import '../../discover/discover_service.dart';
import '../../import/video/video_bridge.dart';
import '../../providers.dart';

/// What to tell the user about a refresh, or null when there's nothing to say.
String? discoverStatusText(DiscoverRefresh r, {required bool hasVideos}) {
  final earlier = hasVideos ? ' Showing what Discover found earlier.' : '';
  return switch (r.status) {
    DiscoverStatus.ok || DiscoverStatus.cancelled => null,
    DiscoverStatus.offline => "You're offline: SousBro couldn't reach www.youtube.com.$earlier",
    DiscoverStatus.timeout => 'YouTube took too long to answer the search, even on a second try.$earlier',
    DiscoverStatus.blocked =>
      "YouTube is refusing searches from this phone right now (a bot check or too many requests). "
          "Try again later.$earlier",
    DiscoverStatus.ytdlp => "The video engine couldn't search YouTube: ${r.message ?? 'unknown error'}.$earlier",
    DiscoverStatus.parse => "The video engine's answer couldn't be read.$earlier",
    DiscoverStatus.engineInit => "The video engine couldn't start: ${r.message ?? 'unknown error'}.",
    DiscoverStatus.noEngine => "Discover needs SousBro's video engine, which isn't available here.",
    DiscoverStatus.rateLimited => 'Discover refreshed recently. Try again a bit later.',
    DiscoverStatus.noQueries => 'Pick a Discover language in Settings > Preferences.',
  };
}

/// Errors an engine update may fix.
bool offersEngineUpdate(DiscoverRefresh r) =>
    r.needsEngineUpdate ||
    switch (r.status) {
      DiscoverStatus.ytdlp || DiscoverStatus.parse || DiscoverStatus.blocked || DiscoverStatus.timeout => true,
      _ => false,
    };

Future<void> showDiscoverDetails(BuildContext context, String details) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.7,
    maxChildSize: 0.95,
    builder: (context, scroll) => Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(child: Text('Details', style: Theme.of(context).textTheme.titleLarge)),
              TextButton.icon(
                key: const Key('discover-details-copy'),
                icon: const Icon(Icons.copy),
                label: const Text('Copy'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: details));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Details copied')));
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            child: SelectableText(details, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ),
        ),
      ],
    ),
  ),
);

/// "Update video engine": yt-dlp from its GitHub releases, as in Settings.
class UpdateEngineButton extends ConsumerStatefulWidget {
  const UpdateEngineButton({super.key, this.onUpdated});
  final VoidCallback? onUpdated;

  @override
  ConsumerState<UpdateEngineButton> createState() => _UpdateEngineButtonState();
}

class _UpdateEngineButtonState extends ConsumerState<UpdateEngineButton> {
  bool _busy = false;

  Future<void> _update() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    String text;
    try {
      final r = await ref.read(videoEngineProvider).updateNow();
      text = r.updated ? 'Video engine updated to ${r.version}.' : 'The video engine is up to date (${r.version}).';
    } on VideoBridgeError catch (e) {
      text = "Couldn't update the video engine: ${e.message}";
    } on Object catch (e) {
      text = "Couldn't update the video engine: $e";
    }
    if (!mounted) return;
    setState(() => _busy = false);
    messenger.showSnackBar(SnackBar(content: Text(text)));
    widget.onUpdated?.call();
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: const Key('discover-update-engine'),
    onPressed: _busy ? null : _update,
    icon: _busy
        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
        : const Icon(Icons.system_update_alt),
    label: const Text('Update video engine'),
  );
}

/// The fallback that always works: the query on YouTube itself (app or site), no search by SousBro.
Uri youtubeSearchUrl(String query) => Uri.https('www.youtube.com', '/results', {'search_query': query});

class SearchOnYouTubeButtons extends StatelessWidget {
  const SearchOnYouTubeButtons(this.queries, {super.key});
  final List<DiscoverQuery> queries;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final q in queries)
        ActionChip(
          avatar: const Icon(Icons.search, size: 18),
          label: Text(q.text),
          onPressed: () => launchUrl(youtubeSearchUrl(q.text), mode: LaunchMode.externalApplication),
        ),
    ],
  );
}
