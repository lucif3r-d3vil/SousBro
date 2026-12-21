import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../providers.dart';
import 'discover_service.dart';

Future<Directory> _discoverDir() async => Directory('${(await getApplicationSupportDirectory()).path}/discover');

final discoverSettingsProvider = Provider<DiscoverSettings>((ref) => DiscoverSettings(ref.watch(sharedPrefsProvider)));

final thumbnailCacheProvider = Provider<ThumbnailCache>((ref) => ThumbnailCache(dir: _discoverDir));

final discoverServiceProvider = Provider<DiscoverService>(
  (ref) => DiscoverService(
    bridge: ref.watch(videoBridgeProvider),
    dir: _discoverDir,
    thumbnails: ref.watch(thumbnailCacheProvider),
    engine: ref.watch(videoEngineProvider),
  ),
);

/// Settings > Preferences > "Show Discover" (default on): the Ask Bro and home entries.
class ShowDiscoverController extends Notifier<bool> {
  @override
  bool build() => ref.watch(discoverSettingsProvider).show;

  Future<void> set(bool on) async {
    state = on;
    await ref.read(discoverSettingsProvider).setShow(on);
    if (!on) await ref.read(discoverServiceProvider).clear();
  }
}

final showDiscoverProvider = NotifierProvider<ShowDiscoverController, bool>(ShowDiscoverController.new);
