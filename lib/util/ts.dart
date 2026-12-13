/// Timestamps are stored in UTC (ISO-8601 with a trailing Z) and shown in local time.
/// Business dates (invoice date, appointment day...) stay plain local yyyy-MM-dd.
String nowUtc() => '${DateTime.now().toUtc().toIso8601String().substring(0, 19)}Z';

/// Parses new (…Z) and legacy (local "yyyy-MM-dd HH:mm:ss") timestamps; returns local time.
DateTime? parseTs(Object? v) {
  final s = '${v ?? ''}'.trim();
  if (s.isEmpty) return null;
  final t = DateTime.tryParse(s.contains('T') ? s : s.replaceFirst(' ', 'T'));
  return t?.toLocal();
}

String hhmm(Object? v) {
  final t = parseTs(v);
  if (t == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}';
}
