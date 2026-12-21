import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../discover/discover_feedback.dart';
import '../../discover/discover_providers.dart';
import '../../discover/discover_queries.dart';
import '../../discover/discover_service.dart';
import '../../discover/discover_video.dart';
import '../../discover/taste_profile.dart';
import '../../providers.dart';
import 'discover_details.dart';

/// Discover: recipe videos picked from what the user saves. Nothing is searched until this
/// screen opens: then at most once a day on its own, or by pull-to-refresh.
class DiscoverScreen extends ConsumerStatefulWidget {
  const DiscoverScreen({super.key});

  @override
  ConsumerState<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends ConsumerState<DiscoverScreen> {
  late final DiscoverService _service = ref.read(discoverServiceProvider);
  DiscoverCache _cache = const DiscoverCache();
  DiscoverRefresh? _last;
  List<DiscoverQuery> _queries = const [];
  String? _stage;
  Set<String> _imported = const {};
  TasteProfile? _profile;
  bool _loading = true;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  @override
  void dispose() {
    unawaited(_service.cancel());
    super.dispose();
  }

  Future<void> _open() async {
    final cache = await _service.load();
    await _readProfile();
    if (!mounted) return;
    setState(() {
      _cache = cache;
      _loading = false;
    });
    if (_service.isDue(cache)) await _refresh(manual: false);
  }

  Future<void> _readProfile() async {
    final recipes = await ref.read(databaseProvider).activeRecipes();
    final prefs = ref.read(askBroPrefsProvider);
    _imported = {for (final r in recipes) ?youtubeVideoId(r.sourceUrl)};
    _profile = TasteProfile.build(recipes, diet: prefs.diet, avoid: prefs.avoid);
  }

  Future<void> _refresh({bool manual = true}) async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _stage = null;
    });
    await _readProfile();
    final settings = ref.read(discoverSettingsProvider);
    _queries = buildDiscoverQueries(_profile!, feedback: settings.feedback, languages: settings.languages);
    final result = await _service.refresh(
      _queries,
      manual: manual,
      onStage: (s) {
        if (mounted) setState(() => _stage = s);
      },
    );
    if (!mounted) return;
    setState(() {
      _refreshing = false;
      _stage = null;
      _cache = result.cache;
      _last = result;
    });
  }

  List<DiscoverVideo> get _videos {
    final settings = ref.read(discoverSettingsProvider);
    return pickDiscoverVideos(
      _cache.videos,
      importedIds: _imported,
      feedback: settings.feedback,
      diet: _profile?.diet,
      avoid: _profile?.avoid ?? const [],
    );
  }

  Future<void> _setFeedback(DiscoverFeedback f) async {
    await ref.read(discoverSettingsProvider).setFeedback(f);
    if (mounted) setState(() {});
  }

  Future<void> _notInterested(DiscoverVideo v) async {
    final settings = ref.read(discoverSettingsProvider);
    final before = settings.feedback;
    final term = _cache.queryFor(v)?.term ?? v.query;
    await _setFeedback(before.notInterested(v.id, term: term, channel: v.channelKey));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: const Text("Got it. You'll see less like this."),
          action: SnackBarAction(label: 'Undo', onPressed: () => _setFeedback(before)),
        ),
      );
  }

  Future<void> _import(DiscoverVideo v) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await ref.read(backgroundImportProvider).enqueue(const Uuid().v4(), v.url);
    if (!mounted) return;
    if (ok) await _setFeedback(ref.read(discoverSettingsProvider).feedback.imported(v.id));
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? "Importing in the background. You'll get a notification when it's ready to review."
                : "SousBro couldn't start the import service. Please try again.",
          ),
          action: ok ? SnackBarAction(label: 'Imports', onPressed: () => context.push('/imports')) : null,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final on = ref.watch(showDiscoverProvider);
    final videos = _videos;
    final last = _last;
    final status = last == null ? null : discoverStatusText(last, hasVideos: videos.isNotEmpty);
    final failed = last != null && last.failed;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Discover'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: on && !_refreshing ? _refresh : null,
          ),
        ],
        bottom: _refreshing
            ? const PreferredSize(preferredSize: Size.fromHeight(4), child: LinearProgressIndicator())
            : null,
      ),
      body: !on
          ? const _Message('Discover is off. Turn it on in Settings > Preferences.')
          : _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  Text(
                    'Recipe videos picked from what you save. Only short search terms go to YouTube; your recipes stay on this phone.',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (_refreshing && _stage != null) ...[
                    const SizedBox(height: 12),
                    Text(_stage!, key: const Key('discover-stage'), style: theme.textTheme.bodyMedium),
                  ],
                  if (last != null && (status != null || last.needsEngineUpdate)) ...[
                    const SizedBox(height: 12),
                    Card(
                      key: const Key('discover-status'),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (status != null) Text(status),
                            if (last.needsEngineUpdate)
                              const Padding(
                                padding: EdgeInsets.only(top: 4),
                                child: Text(
                                  'Video engine update needed: it is over a month old and automatic updates are off.',
                                ),
                              ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                if (last.details.isNotEmpty)
                                  TextButton(
                                    key: const Key('discover-details'),
                                    onPressed: () => showDiscoverDetails(context, last.details),
                                    child: const Text('Details'),
                                  ),
                                if (offersEngineUpdate(last)) UpdateEngineButton(onUpdated: _refresh),
                              ],
                            ),
                            if (failed && _queries.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text('Search on YouTube instead:', style: theme.textTheme.bodySmall),
                              const SizedBox(height: 4),
                              SearchOnYouTubeButtons(_queries),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  if (videos.isEmpty && !_refreshing && status == null)
                    const _Message('Nothing new right now. Pull down to refresh later.'),
                  for (final v in videos)
                    _VideoCard(
                      key: ValueKey('discover-${v.id}'),
                      video: v,
                      why: _cache.queryFor(v)?.why,
                      onImport: () => _import(v),
                      onOpen: () => launchUrl(Uri.parse(v.url), mode: LaunchMode.externalApplication),
                      onNotInterested: () => _notInterested(v),
                    ),
                ],
              ),
            ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(32),
    child: Center(child: Text(text, textAlign: TextAlign.center)),
  );
}

String formatDuration(int? sec) {
  if (sec == null) return '';
  final h = sec ~/ 3600, m = (sec % 3600) ~/ 60, s = sec % 60;
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

class _VideoCard extends ConsumerWidget {
  const _VideoCard({
    super.key,
    required this.video,
    required this.why,
    required this.onImport,
    required this.onOpen,
    required this.onNotInterested,
  });

  final DiscoverVideo video;
  final String? why;
  final VoidCallback onImport;
  final VoidCallback onOpen;
  final VoidCallback onNotInterested;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final meta = [
      ?video.channel,
      if (video.durationSec != null) formatDuration(video.durationSec),
      if (video.short) 'Short',
    ].join(' · ');
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(width: 128, height: 72, child: _Thumbnail(video)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        video.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (why != null) ...[
              const SizedBox(height: 8),
              Text(why!, style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
            ],
            const SizedBox(height: 4),
            Row(
              children: [
                FilledButton.tonalIcon(
                  key: Key('discover-import-${video.id}'),
                  onPressed: onImport,
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('Import'),
                ),
                const SizedBox(width: 8),
                TextButton.icon(onPressed: onOpen, icon: const Icon(Icons.open_in_new), label: const Text('YouTube')),
                const Spacer(),
                IconButton(
                  key: Key('discover-hide-${video.id}'),
                  tooltip: 'Not interested',
                  icon: const Icon(Icons.thumb_down_outlined),
                  onPressed: onNotInterested,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Thumbnail extends ConsumerStatefulWidget {
  const _Thumbnail(this.video);
  final DiscoverVideo video;

  @override
  ConsumerState<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends ConsumerState<_Thumbnail> {
  late final Future<File?> _file = ref.read(thumbnailCacheProvider).get(widget.video);

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Center(child: Icon(Icons.play_circle_outline)),
    );
    return FutureBuilder<File?>(
      future: _file,
      builder: (_, snap) {
        final f = snap.data;
        if (f == null) return placeholder;
        return Image.file(f, fit: BoxFit.cover, errorBuilder: (_, _, _) => placeholder);
      },
    );
  }
}
