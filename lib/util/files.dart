import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/db.dart';

/// Documents/OpenHospitalDZ/<name>, created when missing.
Future<Directory> subDir(String name) async {
  final d = Directory(p.join(await Db.docsDir(), name));
  await d.create(recursive: true);
  return d;
}

/// Opens a file with the default application of the OS.
Future<void> openPath(String path) async {
  if (Platform.isWindows) {
    await Process.run('cmd', ['/c', 'start', '', path]);
  } else if (Platform.isMacOS) {
    await Process.run('open', [path]);
  } else {
    await Process.run('xdg-open', [path]);
  }
}
