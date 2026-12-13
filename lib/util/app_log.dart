import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'ts.dart';

/// Local log file (Documents/OpenHospitalDZ/Logs/app.log, rotated at 2 MB).
/// Never contains patient data: SQL arguments are scrubbed from exception texts.
class AppLog {
  static File? _file;

  static Future<void> init() async {
    try {
      final d = await getApplicationDocumentsDirectory();
      final dir = Directory(p.join(d.path, 'OpenHospitalDZ', 'Logs'));
      await dir.create(recursive: true);
      final f = File(p.join(dir.path, 'app.log'));
      if (f.existsSync() && f.lengthSync() > 2 * 1024 * 1024) {
        f.renameSync(p.join(dir.path, 'app.old.log'));
      }
      _file = f;
      info('app', 'start');
    } catch (_) {/* logging must never stop the application */}
  }

  static String _scrub(String s) {
    var t = s.replaceAll(RegExp(r'args\s*\[[^\]]*\]'), 'args [..]');
    if (t.length > 1200) t = '${t.substring(0, 1200)}…';
    return t;
  }

  static void _write(String level, String where, String msg) {
    try {
      _file?.writeAsStringSync('${nowUtc()} [$level] $where: ${_scrub(msg)}\n',
          mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  static void info(String where, String msg) => _write('INFO', where, msg);
  static void warn(String where, String msg) => _write('WARN', where, msg);
  static void error(String where, Object e, [StackTrace? st]) =>
      _write('ERROR', where, '$e${st == null ? '' : '\n$st'}');

  static Future<List<String>> tail(int n) async {
    try {
      final f = _file;
      if (f == null || !f.existsSync()) return [];
      final lines = await f.readAsLines();
      return lines.length <= n ? lines : lines.sublist(lines.length - n);
    } catch (_) {
      return [];
    }
  }
}
