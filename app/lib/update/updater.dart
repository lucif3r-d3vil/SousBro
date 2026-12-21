import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'releases.dart';
import 'version.dart';

/// Where releases come from (pre-releases included).
const releasesUrl = 'https://api.github.com/repos/lucif3r-d3vil/SousBro/releases?per_page=30';

/// The only hosts the updater talks to: the API, release pages and the release-asset CDN that
/// github.com redirects downloads to. Every redirect is checked against this list.
const updateHosts = {
  'api.github.com',
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
};

class UpdateException implements Exception {
  const UpdateException(this.message);
  final String message;
  @override
  String toString() => 'UpdateException: $message';
}

/// Install needs "Install unknown apps" for SousBro.
class InstallNotAllowed implements Exception {
  const InstallNotAllowed();
}

/// What the Android side does (UpdateBridge.kt, AppInfo).
abstract interface class UpdatePlatform {
  Future<({String version, List<String> abis})> info();
  Future<String> sha256(String path);

  /// Null when the APK is SousBro signed with the installed app's certificate, else why not.
  Future<String?> verifyApk(String path);
  Future<bool> canInstall();
  Future<void> openInstallSettings();
  Future<void> install(String path);
  Future<void> progress(String title, int percent);
  Future<void> progressDone();
}

class MethodChannelUpdatePlatform implements UpdatePlatform {
  MethodChannelUpdatePlatform(this._sha256);
  final Future<String> Function(String path) _sha256;
  static const _app = MethodChannel('sousbro/app');
  static const _ch = MethodChannel('sousbro/update');

  @override
  Future<({String version, List<String> abis})> info() async {
    final m = (await _app.invokeMapMethod<String, Object?>('info'))!;
    return (version: m['version']! as String, abis: (m['abis']! as List).cast<String>());
  }

  @override
  Future<String> sha256(String path) => _sha256(path);
  @override
  Future<String?> verifyApk(String path) => _ch.invokeMethod<String>('verifyApk', {'path': path});
  @override
  Future<bool> canInstall() async => await _ch.invokeMethod<bool>('canInstall') ?? false;
  @override
  Future<void> openInstallSettings() => _ch.invokeMethod('openInstallSettings');
  @override
  Future<void> install(String path) => _ch.invokeMethod('install', {'path': path});
  @override
  Future<void> progress(String title, int percent) =>
      _ch.invokeMethod('progress', {'title': title, 'percent': percent});
  @override
  Future<void> progressDone() => _ch.invokeMethod('progressDone');
}

class UpdateCheck {
  const UpdateCheck(this.installed, this.release);
  final AppVersion installed;
  final Release? release; // null: up to date
}

/// Checks GitHub Releases, downloads the APK for this phone, verifies its SHA-256 (against the
/// release's SHA256SUMS.txt) and signing certificate, and hands it to Android's installer.
class Updater {
  Updater({required this.dio, required this.platform, required this.prefs, required this.dir, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final Dio dio;
  final UpdatePlatform platform;
  final SharedPreferences prefs;

  /// Downloads live here (app cache); deleted after install or after [apkTtl].
  final Directory dir;
  final DateTime Function() _now;

  static const autoCheckKey = 'update_auto_check';
  static const _lastCheckKey = 'update_last_check';
  static const checkInterval = Duration(days: 1);
  static const apkTtl = Duration(hours: 24);
  static const _tries = 3;

  bool get autoCheck => prefs.getBool(autoCheckKey) ?? true;
  Future<void> setAutoCheck(bool on) => prefs.setBool(autoCheckKey, on);

  DateTime? get lastCheck {
    final ms = prefs.getInt(_lastCheckKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  /// On app start: at most once a day, and never when automatic checks are off (no network).
  Future<UpdateCheck?> autoCheckIfDue() async {
    if (!autoCheck) return null;
    final last = lastCheck;
    if (last != null && _now().difference(last) < checkInterval) return null;
    return checkNow();
  }

  Future<UpdateCheck> checkNow() async {
    final installed = AppVersion.tryParse((await platform.info()).version) ?? const AppVersion(0, 0, 0);
    final res = await _get<Object?>(releasesUrl, ResponseType.json, headers: {'Accept': 'application/vnd.github+json'});
    if (res.statusCode != 200) {
      throw UpdateException('GitHub answered with HTTP ${res.statusCode}. Try again later.');
    }
    await prefs.setInt(_lastCheckKey, _now().toUtc().millisecondsSinceEpoch);
    return UpdateCheck(installed, newestUpdate(parseReleases(res.data), installed));
  }

  /// Downloads and verifies the update. Any mismatch deletes the file and throws.
  Future<File> download(Release release, {void Function(int received, int total)? onProgress}) async {
    final abis = (await platform.info()).abis;
    final apk = pickApk(release.assets, abis);
    if (apk == null) throw UpdateException('This release has no download for this phone (${abis.join(', ')}).');
    final sumsAsset = release.assets.where((a) => a.name == checksumsAsset).firstOrNull;
    if (sumsAsset == null) throw const UpdateException('This release has no $checksumsAsset, so it was refused.');
    final sums = await _get<String>(sumsAsset.url, ResponseType.plain);
    if (sums.statusCode != 200) throw UpdateException('Couldn\'t download $checksumsAsset (HTTP ${sums.statusCode}).');
    final expected = parseSha256Sums(sums.data ?? '')[apk.name];
    if (expected == null) throw UpdateException('$checksumsAsset doesn\'t list ${apk.name}, so it was refused.');

    await dir.create(recursive: true);
    final file = File('${dir.path}/update-${release.version}.apk');
    final part = File('${file.path}.part');
    try {
      await _downloadResumable(apk.url, part, apk.size, onProgress);
      final actual = (await platform.sha256(part.path)).toLowerCase();
      if (actual != expected) {
        throw const UpdateException("The download doesn't match its checksum, so it was refused.");
      }
      if (await file.exists()) await file.delete();
      await part.rename(file.path);
      final reason = await platform.verifyApk(file.path);
      if (reason != null) throw UpdateException(reason);
      return file;
    } on UpdateException {
      for (final f in [part, file]) {
        if (await f.exists()) await f.delete();
      }
      rethrow;
    } finally {
      await platform.progressDone().catchError((Object _) {});
    }
  }

  /// Asks Android to install [apk]; Android shows its own confirmation.
  Future<void> install(File apk) async {
    if (!await platform.canInstall()) throw const InstallNotAllowed();
    await platform.install(apk.path);
  }

  /// On app start: drop downloads older than [apkTtl] and ones already installed.
  Future<void> cleanup() async {
    if (!await dir.exists()) return;
    AppVersion? installed;
    try {
      installed = AppVersion.tryParse((await platform.info()).version);
    } catch (_) {}
    await for (final f in dir.list()) {
      if (f is! File) continue;
      final old = _now().difference(await f.lastModified()) > apkTtl;
      final v = AppVersion.tryParse(RegExp(r'^update-(.+?)\.apk').firstMatch(f.uri.pathSegments.last)?[1] ?? '');
      final done = installed != null && v != null && !(v > installed);
      if (old || done) await f.delete();
    }
  }

  Future<void> _downloadResumable(String url, File part, int size, void Function(int, int)? onProgress) async {
    for (var attempt = 1; ; attempt++) {
      try {
        final have = await part.exists() ? await part.length() : 0;
        final res = await _get<ResponseBody>(
          url,
          ResponseType.stream,
          headers: {if (have > 0) 'Range': 'bytes=$have-'},
        );
        final code = res.statusCode ?? 0;
        if (code == 416 && have > 0 && have == size) return; // already complete
        if (code != 200 && code != 206) throw UpdateException('The download failed (HTTP $code).');
        // 200 means the server ignored the range: start over.
        final sink = part.openWrite(mode: code == 206 ? FileMode.append : FileMode.write);
        var received = code == 206 ? have : 0;
        final total = size > 0 ? size : received + (int.tryParse(res.headers.value('content-length') ?? '') ?? 0);
        var lastPct = -1;
        try {
          await for (final chunk in res.data!.stream) {
            sink.add(chunk);
            received += chunk.length;
            onProgress?.call(received, total);
            final pct = total > 0 ? received * 100 ~/ total : -1;
            if (pct != lastPct) {
              lastPct = pct;
              unawaited(platform.progress('Downloading SousBro update', pct).catchError((Object _) {}));
            }
          }
        } finally {
          await sink.close();
        }
        if (size > 0 && received != size) throw const UpdateException('The download was cut off.');
        return;
      } on UpdateException catch (e) {
        if (attempt >= _tries || !e.message.contains('cut off')) rethrow;
      } on DioException catch (_) {
        if (attempt >= _tries) throw const UpdateException('The download failed. Check your connection and try again.');
      } on FileSystemException catch (_) {
        if (attempt >= _tries) rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 500 * pow(3, attempt).toInt()));
    }
  }

  /// GET over HTTPS to [updateHosts] only, following redirects by hand so each hop is checked.
  Future<Response<T>> _get<T>(String url, ResponseType type, {Map<String, String> headers = const {}}) async {
    var uri = Uri.parse(url);
    for (var hop = 0; hop < 6; hop++) {
      if (uri.scheme != 'https' || !updateHosts.contains(uri.host)) {
        throw UpdateException('Refused to download from ${uri.host} (not a GitHub release host).');
      }
      final res = await dio.getUri<T>(
        uri,
        options: Options(
          responseType: type,
          followRedirects: false,
          headers: headers,
          validateStatus: (_) => true,
          receiveTimeout: const Duration(seconds: 60),
        ),
      );
      final code = res.statusCode ?? 0;
      if (code >= 300 && code < 400 && res.headers.value('location') != null) {
        if (res.data case final ResponseBody body) {
          await body.stream.drain<void>();
        }
        uri = uri.resolve(res.headers.value('location')!);
        continue;
      }
      return res;
    }
    throw const UpdateException('Too many redirects.');
  }
}
