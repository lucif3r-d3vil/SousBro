import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/update/releases.dart';
import 'package:sousbro/update/updater.dart';
import 'package:sousbro/update/version.dart';

import 'helpers/fake_http.dart';

AppVersion v(String s) => AppVersion.tryParse(s)!;

class FakePlatform implements UpdatePlatform {
  String version = '0.3.0';
  List<String> abis = ['arm64-v8a', 'armeabi-v7a', 'armeabi'];
  String hash = _goodHash;
  String? verifyReason;
  bool allowed = true;
  final installed = <String>[];

  @override
  Future<({String version, List<String> abis})> info() async => (version: version, abis: abis);
  @override
  Future<String> sha256(String path) async => hash;
  @override
  Future<String?> verifyApk(String path) async => verifyReason;
  @override
  Future<bool> canInstall() async => allowed;
  @override
  Future<void> openInstallSettings() async {}
  @override
  Future<void> install(String path) async => installed.add(path);
  @override
  Future<void> progress(String title, int percent) async {}
  @override
  Future<void> progressDone() async {}
}

const _goodHash = 'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90';
final _apkBytes = List.generate(1000, (i) => i % 256);
const _dl = 'https://github.com/lucif3r-d3vil/SousBro/releases/download/v0.4.0-beta.1';
const _cdn = 'https://release-assets.githubusercontent.com/x';

Map<String, Object?> _release(String tag, {bool prerelease = true, bool draft = false, bool sums = true}) => {
  'tag_name': tag,
  'name': 'SousBro $tag',
  'body': 'Backup and restore.\nIn-app updates.',
  'draft': draft,
  'prerelease': prerelease,
  'assets': [
    for (final abi in supportedAbis)
      {
        'name': 'SousBro-${tag.substring(1)}-$abi.apk',
        'browser_download_url': '$_dl/SousBro-${tag.substring(1)}-$abi.apk',
        'size': 1000,
      },
    if (sums) {'name': 'SHA256SUMS.txt', 'browser_download_url': '$_dl/SHA256SUMS.txt', 'size': 300},
  ],
};

Route _json(Object body) =>
    (_) => ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        'content-type': ['application/json'],
      },
    );

Route _bytes(List<int> b, {int status = 200}) =>
    (_) => ResponseBody(Stream.value(Uint8List.fromList(b)), status);

Future<(Updater, FakeAdapter, FakePlatform, Directory)> _updater(
  Map<String, Route> routes, {
  Map<String, Object> prefs = const {},
  DateTime? now,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final p = await SharedPreferences.getInstance();
  final adapter = FakeAdapter(routes);
  final platform = FakePlatform();
  final dir = await Directory.systemTemp.createTemp('sousbro_update');
  final u = Updater(dio: fakeDio(adapter), platform: platform, prefs: p, dir: dir, now: now == null ? null : () => now);
  return (u, adapter, platform, dir);
}

Map<String, Route> _downloadRoutes({String sumsHash = _goodHash, List<int>? apk}) => {
  '$_dl/SHA256SUMS.txt': redirect('$_cdn/sums', 302),
  '$_cdn/sums': (_) => ResponseBody.fromString(
    '$sumsHash  SousBro-0.4.0-beta.1-arm64-v8a.apk\n${'0' * 64}  SousBro-0.4.0-beta.1-x86_64.apk\n',
    200,
  ),
  '$_dl/SousBro-0.4.0-beta.1-arm64-v8a.apk': redirect('$_cdn/apk', 302),
  '$_cdn/apk': _bytes(apk ?? _apkBytes),
};

Release _parsed({bool sums = true}) => parseReleases([_release('v0.4.0-beta.1', sums: sums)]).single;

void main() {
  group('version comparison', () {
    test('numbers, then pre-release before release', () {
      expect(v('0.3.0') > v('0.2.9'), isTrue);
      expect(v('0.10.0') > v('0.9.9'), isTrue);
      expect(v('1.0.0') > v('0.99.99'), isTrue);
      expect(v('0.4.0') > v('0.4.0-rc.1'), isTrue);
      expect(v('0.4.0-rc.1') > v('0.4.0-beta.2'), isTrue);
      expect(v('0.4.0-beta.10') > v('0.4.0-beta.2'), isTrue); // numeric, not text
      expect(v('0.4.0-beta.2') > v('0.4.0-beta'), isTrue); // more identifiers sort later
      expect(v('0.4.0-beta') > v('0.4.0-1'), isTrue); // numbers sort before words
      expect(v('0.4.0-alpha') > v('0.3.0'), isTrue);
    });

    test('tags with a v, build numbers and short forms', () {
      expect(v('v0.4.0'), v('0.4.0+7'));
      expect(v('0.4'), v('0.4.0'));
      expect(AppVersion.tryParse('latest'), isNull);
      expect(AppVersion.tryParse('v0.4.0 beta'), isNull);
    });

    test('newest update includes pre-releases and skips drafts', () {
      final rs = parseReleases([
        _release('v0.3.0', prerelease: false),
        _release('v0.4.0-beta.1'),
        _release('v0.5.0', draft: true),
        {'tag_name': 'nightly', 'assets': []},
      ]);
      expect(rs.map((r) => r.tag), ['v0.3.0', 'v0.4.0-beta.1']);
      expect(newestUpdate(rs, v('0.3.0'))!.tag, 'v0.4.0-beta.1');
      expect(newestUpdate(rs, v('0.4.0-beta.1')), isNull);
      expect(newestUpdate(rs, v('0.4.0')), isNull);
    });
  });

  group('ABI selection', () {
    final assets = [
      const ReleaseAsset(name: 'SousBro-0.4.0-arm64-v8a-debug.apk', url: 'u0', size: 1),
      const ReleaseAsset(name: 'SousBro-0.4.0-armeabi-v7a.apk', url: 'u1', size: 1),
      const ReleaseAsset(name: 'SousBro-0.4.0-arm64-v8a.apk', url: 'u2', size: 1),
      const ReleaseAsset(name: 'SousBro-0.4.0-x86_64.apk', url: 'u3', size: 1),
      const ReleaseAsset(name: 'SHA256SUMS.txt', url: 'u4', size: 1),
    ];

    test("follows the device's ABI order and skips debug builds", () {
      expect(pickApk(assets, ['arm64-v8a', 'armeabi-v7a', 'armeabi'])!.url, 'u2');
      expect(pickApk(assets, ['armeabi-v7a', 'armeabi'])!.url, 'u1');
      expect(pickApk(assets, ['x86_64', 'x86', 'arm64-v8a'])!.url, 'u3');
      expect(pickApk(assets, ['x86']), isNull);
      // Flutter's own split-APK names work too.
      expect(
        pickApk([const ReleaseAsset(name: 'app-arm64-v8a-release.apk', url: 'f', size: 1)], ['arm64-v8a'])!.url,
        'f',
      );
    });

    test('parses SHA256SUMS.txt', () {
      final sums = parseSha256Sums('${'A' * 64}  a.apk\n${'b' * 64} *b.apk\nnot a line\n');
      expect(sums, {'a.apk': 'a' * 64, 'b.apk': 'b' * 64});
    });
  });

  group('checks', () {
    test('no network call when automatic checks are off', () async {
      final (u, adapter, _, _) = await _updater({}, prefs: {Updater.autoCheckKey: false});
      expect(await u.autoCheckIfDue(), isNull);
      expect(adapter.requests, isEmpty);
    });

    test('automatic checks are on by default and run at most once a day', () async {
      final now = DateTime.utc(2026, 12, 21, 9);
      final (u, adapter, _, _) = await _updater({
        releasesUrl: _json([_release('v0.4.0-beta.1')]),
      }, now: now);
      final check = await u.autoCheckIfDue();
      expect(check!.release!.tag, 'v0.4.0-beta.1');
      expect(check.release!.notes, contains('In-app updates'));
      expect(await u.autoCheckIfDue(), isNull);
      expect(adapter.requests, hasLength(1));
    });

    test('up to date', () async {
      final (u, _, platform, _) = await _updater({
        releasesUrl: _json([_release('v0.4.0-beta.1')]),
      });
      platform.version = '0.4.0';
      expect((await u.checkNow()).release, isNull);
    });
  });

  group('download', () {
    test('verified APK is kept and handed to the installer', () async {
      final (u, adapter, platform, _) = await _updater(_downloadRoutes());
      final file = await u.download(_parsed());
      expect(file.readAsBytesSync(), _apkBytes);
      expect(adapter.requests.map((r) => r.uri.host).toSet(), {'github.com', 'release-assets.githubusercontent.com'});
      await u.install(file);
      expect(platform.installed, [file.path]);
    });

    test('checksum mismatch is refused and the file deleted', () async {
      final (u, _, _, dir) = await _updater(_downloadRoutes(sumsHash: 'f' * 64));
      await expectLater(
        u.download(_parsed()),
        throwsA(isA<UpdateException>().having((e) => e.message, 'message', contains('checksum'))),
      );
      expect(dir.listSync(), isEmpty);
    });

    test('signing certificate mismatch is refused and the file deleted', () async {
      final (u, _, platform, dir) = await _updater(_downloadRoutes());
      platform.verifyReason = "The update isn't signed with the same key as this app, so it was refused.";
      await expectLater(
        u.download(_parsed()),
        throwsA(isA<UpdateException>().having((e) => e.message, 'message', contains('same key'))),
      );
      expect(dir.listSync(), isEmpty);
      expect(platform.installed, isEmpty);
    });

    test('a release without SHA256SUMS.txt is refused before downloading', () async {
      final (u, adapter, _, _) = await _updater(_downloadRoutes());
      await expectLater(u.download(_parsed(sums: false)), throwsA(isA<UpdateException>()));
      expect(adapter.requests, isEmpty);
    });

    test('a redirect to a host outside GitHub is refused', () async {
      final routes = _downloadRoutes()..['$_dl/SHA256SUMS.txt'] = redirect('https://evil.example/sums', 302);
      final (u, adapter, _, _) = await _updater(routes);
      await expectLater(
        u.download(_parsed()),
        throwsA(isA<UpdateException>().having((e) => e.message, 'message', contains('evil.example'))),
      );
      expect(adapter.requests.any((r) => r.uri.host == 'evil.example'), isFalse);
    });

    test('a dropped download resumes with a Range request', () async {
      final routes = _downloadRoutes();
      var calls = 0;
      routes['$_cdn/apk'] = (req) {
        calls++;
        if (calls == 1) {
          return ResponseBody(
            Stream.fromIterable([Uint8List.fromList(_apkBytes.sublist(0, 400))])
                .followedBy(Stream.error(DioException(requestOptions: req, type: DioExceptionType.connectionError))),
            200,
          );
        }
        expect(req.headers['Range'], 'bytes=400-');
        return ResponseBody(Stream.value(Uint8List.fromList(_apkBytes.sublist(400))), 206);
      };
      final (u, _, _, _) = await _updater(routes);
      final file = await u.download(_parsed());
      expect(file.readAsBytesSync(), _apkBytes);
      expect(calls, 2);
    });

    test('install needs "Install unknown apps"', () async {
      final (u, _, platform, dir) = await _updater({});
      platform.allowed = false;
      final apk = File('${dir.path}/update-0.4.0.apk')..writeAsBytesSync([1]);
      await expectLater(u.install(apk), throwsA(isA<InstallNotAllowed>()));
      expect(platform.installed, isEmpty);
    });

    test('cleanup drops installed and day-old downloads', () async {
      final (u, _, platform, dir) = await _updater({}, now: DateTime.now().add(const Duration(hours: 1)));
      platform.version = '0.4.0-beta.1';
      final installed = File('${dir.path}/update-0.4.0-beta.1.apk')..writeAsBytesSync([1]);
      final newer = File('${dir.path}/update-0.5.0.apk')..writeAsBytesSync([1]);
      final stale = File('${dir.path}/update-0.6.0.apk.part')..writeAsBytesSync([1]);
      stale.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 30)));
      await u.cleanup();
      expect([installed.existsSync(), newer.existsSync(), stale.existsSync()], [false, true, false]);
    });
  });
}

extension on Stream<Uint8List> {
  Stream<Uint8List> followedBy(Stream<Uint8List> next) async* {
    yield* this;
    yield* next;
  }
}
