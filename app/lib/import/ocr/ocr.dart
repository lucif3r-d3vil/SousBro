import '../video/video_bridge.dart';
import 'tessdata.dart';

/// What on-device OCR of a clip gave.
sealed class OcrOutcome {
  const OcrOutcome();
}

class OcrText extends OcrOutcome {
  const OcrText({required this.frames, required this.kept, required this.text});
  final int frames;
  final int kept;

  /// Unique lines, in the order they first appeared.
  final String text;
}

/// OCR didn't run. [dataMissing]: the language data isn't downloaded yet (the app offers it).
class OcrSkipped extends OcrOutcome {
  const OcrSkipped(this.reason, {this.dataMissing = false});
  final String reason;
  final bool dataMissing;
}

/// Reads on-screen text from a downloaded clip, on the device.
abstract interface class OcrEngine {
  Future<OcrOutcome> read(String videoPath, {required String processId});
}

/// Max frames and rate for the OCR fallback (about one frame per second, one minute).
const ocrMaxFrames = 60;
const ocrFps = 1.0;

/// Tesseract (tesseract4android) through the video bridge, with the best installed language set.
class TesseractOcr implements OcrEngine {
  TesseractOcr(this.bridge, this.store);
  final VideoBridge bridge;
  final TessdataStore store;

  @override
  Future<OcrOutcome> read(String videoPath, {required String processId}) async {
    final set = store.active;
    if (set == null) {
      return OcrSkipped(
        'the on-screen text reader is not downloaded yet (${TessdataSet.fast.sizeLabel})',
        dataMissing: true,
      );
    }
    try {
      final r = await bridge.ocrFrames(
        videoPath,
        processId: processId,
        dataPath: store.dataPath(set),
        languages: set.languages,
        hashes: set.hashes,
        maxFrames: ocrMaxFrames,
        fps: ocrFps,
      );
      return OcrText(frames: r.frames, kept: r.kept, text: mergeOcrLines(r.texts));
    } on VideoBridgeError catch (e) {
      return OcrSkipped('OCR failed: ${e.message}');
    }
  }
}

/// The unique, useful lines of several frames' OCR text, in first-seen order.
String mergeOcrLines(Iterable<String> texts) {
  final seen = <String>{};
  final out = <String>[];
  for (final t in texts) {
    for (final raw in t.split('\n')) {
      final line = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (line.length < 2 || !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(line)) continue;
      if (seen.add(line.toLowerCase())) out.add(line);
    }
  }
  return out.join('\n');
}
