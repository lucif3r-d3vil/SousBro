import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

/// One Tesseract language file, pinned by size and SHA-256 (tesseract-ocr/tessdata_* tag 4.1.0).
class TessdataFile {
  const TessdataFile(this.language, this.bytes, this.sha256);
  final String language;
  final int bytes;
  final String sha256;
  String get name => '$language.traineddata';
}

/// The OCR language data: English, Hindi and Marathi. Downloaded on first use only after the user
/// agrees (the size is shown), from github.com (the only use of that host besides yt-dlp updates).
enum TessdataSet {
  fast('Standard', 'tessdata_fast', [
    TessdataFile('eng', 4113088, '7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2'),
    TessdataFile('hin', 1122751, '4c73ffc59d497c186b19d1e90f5d721d678ea6b2e277b719bee4e2af12271825'),
    TessdataFile('mar', 2118233, '0ba3f2d116972e72fe9e176bc84c38e81dfb6670f4ed1f7f6c8e16a27da7cb61'),
  ]),
  best('Better accuracy', 'tessdata_best', [
    TessdataFile('eng', 15400601, '8280aed0782fe27257a68ea10fe7ef324ca0f8d85bd2fd145d1c2b560bcb66ba'),
    TessdataFile('hin', 11895564, 'bd2e65a2184af08a167b0be2439e91fa5edbc4394399ca2f692b843ae26e78d6'),
    TessdataFile('mar', 13437670, '799405456528ffd688bc8173ea9179c0646120436ac35099dccb175c4c70f652'),
  ]);

  const TessdataSet(this.label, this.repo, this.files);
  final String label;
  final String repo;
  final List<TessdataFile> files;

  static const tag = '4.1.0';

  int get totalBytes => files.fold(0, (n, f) => n + f.bytes);

  /// "7.4 MB"
  String get sizeLabel => '${(totalBytes / 1000000).toStringAsFixed(1)} MB';

  String get languages => files.map((f) => f.language).join('+');

  Map<String, String> get hashes => {for (final f in files) f.name: f.sha256};

  /// github.com serves the file by redirecting to raw.githubusercontent.com.
  String url(TessdataFile f) => 'https://github.com/tesseract-ocr/$repo/raw/$tag/${f.name}';
}

/// The OCR data couldn't be downloaded or didn't match its checksum.
class TessdataError implements Exception {
  const TessdataError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Where the language data lives: `<app support>/tessdata/<set>/tessdata/<lang>.traineddata`.
class TessdataStore {
  TessdataStore(this.root, {Dio? dio, required this.sha256})
    : _dio =
          dio ??
          Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(minutes: 2)));

  final Directory root;
  final Dio _dio;

  /// SHA-256 of a file (the video bridge computes it natively).
  final Future<String> Function(String path) sha256;

  static Future<TessdataStore> open({required Future<String> Function(String path) sha256}) async =>
      TessdataStore(Directory('${(await getApplicationSupportDirectory()).path}/tessdata'), sha256: sha256);

  /// The folder Tesseract is given (it holds `tessdata/`).
  String dataPath(TessdataSet set) => '${root.path}/${set.name}';

  File _file(TessdataSet set, TessdataFile f) => File('${dataPath(set)}/tessdata/${f.name}');

  /// All files present with their pinned sizes (checksums are checked before every use).
  bool installed(TessdataSet set) => set.files.every((f) {
    final file = _file(set, f);
    return file.existsSync() && file.lengthSync() == f.bytes;
  });

  /// The best installed set, or null.
  TessdataSet? get active => installed(TessdataSet.best)
      ? TessdataSet.best
      : installed(TessdataSet.fast)
      ? TessdataSet.fast
      : null;

  /// Downloads [set] and checks every file against its pinned SHA-256; a bad file is deleted.
  /// [onProgress] gets (bytes so far, total).
  Future<void> download(
    TessdataSet set, {
    void Function(int done, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    var done = 0;
    for (final f in set.files) {
      final target = _file(set, f);
      if (target.existsSync() && target.lengthSync() == f.bytes && await sha256(target.path) == f.sha256) {
        done += f.bytes;
        onProgress?.call(done, set.totalBytes);
        continue;
      }
      await target.parent.create(recursive: true);
      final part = File('${target.path}.part');
      final base = done;
      try {
        await _dio.download(
          set.url(f),
          part.path,
          cancelToken: cancelToken,
          onReceiveProgress: (n, _) => onProgress?.call(base + n, set.totalBytes),
        );
      } on DioException catch (e) {
        if (part.existsSync()) await part.delete();
        if (e.type == DioExceptionType.cancel) rethrow;
        throw TessdataError("Couldn't download the text reader (${f.name}). Check your connection and try again.");
      }
      if (part.lengthSync() != f.bytes || await sha256(part.path) != f.sha256) {
        await part.delete();
        throw TessdataError('The downloaded text reader (${f.name}) failed its checksum and was deleted.');
      }
      await part.rename(target.path);
      done += f.bytes;
      onProgress?.call(done, set.totalBytes);
    }
  }

  Future<void> delete(TessdataSet set) async {
    final dir = Directory(dataPath(set));
    if (dir.existsSync()) await dir.delete(recursive: true);
  }
}
