/// Finds cooking durations in step text: "10 minutes", "1-2 hrs", "1 hour 30 minutes",
/// "१० मिनट", "५ ते ७ मिनिटे". A range alerts at its lower bound, so the cook can check
/// doneness early; the label still shows the whole range.
class StepTimer {
  const StepTimer({
    required this.seconds,
    this.maxSeconds,
    required this.label,
    required this.start,
    required this.end,
  });

  /// When the timer goes off (a range's lower bound).
  final int seconds;
  final int? maxSeconds;
  final String label;

  /// Where it was found in the text.
  final int start, end;

  @override
  String toString() => 'StepTimer($label, ${seconds}s)';
}

const _devanagariZero = 0x0966;

/// "१२" -> "12". Same length, so match offsets still line up with the original text.
String latinDigits(String s) => String.fromCharCodes([
  for (final c in s.runes) (c >= _devanagariZero && c <= _devanagariZero + 9) ? 0x30 + c - _devanagariZero : c,
]);

const _num = r'(?:\d+\s?[½¼¾]|\d+(?:[.,]\d+)?|[½¼¾])';
const _sep = r'\s*(?:-|–|—|to|or|से|ते|किंवा|या)\s*';
const _units =
    r'(hours?|hrs?|h|minutes?|mins?|seconds?|secs?|s'
    r'|घ[ंण्]+ट[\u0900-\u097F]*|तास[\u0900-\u097F]*'
    r'|मिन[िी]?ट[\u0900-\u097F]*'
    r'|सेकं[डद][\u0900-\u097F]*)';
final _pattern = RegExp('($_num)(?:$_sep($_num))?\\s*$_units(?![A-Za-z])', caseSensitive: false);
final _halfHour = RegExp(r'half an? hour|आधा घंटा|आधे घंटे|अर्धा तास', caseSensitive: false);
final _joiner = RegExp(r'^\s*(?:,|and|और|आणि)?\s*$', caseSensitive: false);

int _unitSeconds(String u) {
  final l = u.toLowerCase();
  if (l.startsWith('h') || l.startsWith('घ') || l.startsWith('त')) return 3600;
  if (l.startsWith('m') || l.startsWith('मि')) return 60;
  return 1;
}

double _parseNum(String s) {
  s = s.replaceAll(' ', '');
  const glyphs = {'½': 0.5, '¼': 0.25, '¾': 0.75};
  final last = s.isEmpty ? '' : s[s.length - 1];
  if (glyphs.containsKey(last)) {
    final whole = s.length > 1 ? double.parse(s.substring(0, s.length - 1)) : 0.0;
    return whole + glyphs[last]!;
  }
  return double.parse(s.replaceAll(',', '.'));
}

List<StepTimer> parseTimers(String text) {
  final t = latinDigits(text);
  final found = <({int lo, int? hi, int unit, int start, int end})>[];
  for (final m in _pattern.allMatches(t)) {
    final unit = _unitSeconds(m[3]!);
    final lo = (_parseNum(m[1]!) * unit).round();
    final hi = m[2] == null ? null : (_parseNum(m[2]!) * unit).round();
    if (lo <= 0) continue;
    found.add((lo: lo, hi: hi, unit: unit, start: m.start, end: m.end));
  }
  for (final m in _halfHour.allMatches(t)) {
    found.add((lo: 1800, hi: null, unit: 3600, start: m.start, end: m.end));
  }
  found.sort((a, b) => a.start.compareTo(b.start));

  // "1 hour 30 minutes": adjacent parts in falling units make one timer.
  final merged = <({int lo, int? hi, int unit, int start, int end})>[];
  for (final f in found) {
    final prev = merged.lastOrNull;
    if (prev != null &&
        prev.hi == null &&
        f.hi == null &&
        f.unit < prev.unit &&
        _joiner.hasMatch(t.substring(prev.end, f.start))) {
      merged[merged.length - 1] = (lo: prev.lo + f.lo, hi: null, unit: f.unit, start: prev.start, end: f.end);
    } else {
      merged.add(f);
    }
  }
  return [
    for (final f in merged)
      StepTimer(
        seconds: (f.hi != null && f.hi! < f.lo) ? f.hi! : f.lo,
        maxSeconds: f.hi == null ? null : (f.hi! < f.lo ? f.lo : f.hi),
        label: f.hi == null ? formatDuration(f.lo) : formatRange(f.lo, f.hi!),
        start: f.start,
        end: f.end,
      ),
  ];
}

/// 90 -> "1 min 30 s", 5400 -> "1 h 30 min".
String formatDuration(int sec) {
  final h = sec ~/ 3600, m = (sec % 3600) ~/ 60, s = sec % 60;
  return [if (h > 0) '$h h', if (m > 0) '$m min', if (s > 0) '$s s'].join(' ');
}

/// "10–12 min", "1–2 h"; mixed units spell out both ends.
String formatRange(int lo, int hi) {
  if (hi < lo) (lo, hi) = (hi, lo);
  for (final (unit, name) in [(3600, 'h'), (60, 'min'), (1, 's')]) {
    if (lo % unit == 0 && hi % unit == 0 && lo >= unit) return '${lo ~/ unit}–${hi ~/ unit} $name';
  }
  return '${formatDuration(lo)} – ${formatDuration(hi)}';
}

/// A countdown: "9:05", "1:02:00".
String formatClock(Duration d) {
  final total = d.inSeconds.clamp(0, 1 << 31);
  final h = total ~/ 3600, m = (total % 3600) ~/ 60, s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}
