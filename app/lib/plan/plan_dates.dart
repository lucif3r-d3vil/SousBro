/// Plan days are local calendar dates stored as `yyyy-MM-dd`. Dates here are UTC midnights,
/// so adding days never trips over daylight saving.
DateTime dateOnly(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// The Monday of [d]'s week.
DateTime weekStart(DateTime d) {
  final day = dateOnly(d);
  return day.subtract(Duration(days: day.weekday - DateTime.monday));
}

/// The Monday [offset] weeks after the week of [today] (negative: earlier).
DateTime weekAt(DateTime today, int offset) => weekStart(today).add(Duration(days: 7 * offset));

/// Monday to Sunday of the week starting [monday].
List<DateTime> weekDays(DateTime monday) => [for (var i = 0; i < 7; i++) monday.add(Duration(days: i))];

String dayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime parseDayKey(String key) {
  final p = key.split('-').map(int.parse).toList();
  return DateTime.utc(p[0], p[1], p[2]);
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// "21 Dec".
String shortDate(DateTime d) => '${d.day} ${_months[d.month - 1]}';

/// "21–27 Dec", "29 Dec – 4 Jan".
String weekLabel(DateTime monday) {
  final sunday = monday.add(const Duration(days: 6));
  if (monday.month == sunday.month) return '${monday.day}–${sunday.day} ${_months[sunday.month - 1]}';
  return '${shortDate(monday)} – ${shortDate(sunday)}';
}

/// "This week", "Next week", "Last week", else the dates.
String weekTitle(DateTime today, DateTime monday) {
  final weeks = monday.difference(weekStart(today)).inDays ~/ 7;
  return switch (weeks) {
    0 => 'This week',
    1 => 'Next week',
    -1 => 'Last week',
    _ => weekLabel(monday),
  };
}
