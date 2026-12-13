/// Maps a database exception to a translation key.
/// Triggers raise "ohdz:<key>"; constraints map to in_use / duplicate.
String dbErrorKey(Object e, {String? table}) {
  final m = e.toString();
  final t = RegExp(r'ohdz:([a-z_]+)').firstMatch(m);
  if (t != null) return t.group(1)!;
  if (m.contains('FOREIGN KEY')) return 'in_use';
  if (m.contains('UNIQUE')) return table == 'patient' ? 'duplicate_patient' : 'duplicate';
  return 'db_error';
}
