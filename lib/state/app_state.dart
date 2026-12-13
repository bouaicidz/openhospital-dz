import 'dart:async';
import 'dart:isolate';

import 'package:flutter/material.dart';

import '../db/db.dart';
import '../util/app_log.dart';
import '../util/ts.dart';
import 'guard.dart';

const List<Color> accentColors = [
  Color(0xFF00796B), // teal
  Color(0xFF1565C0), // blue
  Color(0xFF3949AB), // indigo
  Color(0xFF7B1FA2), // purple
  Color(0xFFC2185B), // rose
  Color(0xFFEF6C00), // orange
  Color(0xFF2E7D32), // green
];

enum LoginStatus { ok, bad, locked }

class LoginResult {
  final LoginStatus status;
  final int minutes; // remaining lock time when locked
  const LoginResult(this.status, [this.minutes = 0]);
}

class AppState extends ChangeNotifier {
  static const int maxAttempts = 5;
  static const int lockMinutes = 15;
  final Map<String, int> _unknownFails = {};

  String lang = 'ar';
  Map<String, Object?>? user;
  int navIndex = 0;

  ThemeMode themeMode = ThemeMode.system;
  int accent = 0;
  double fontScale = 1.0;
  int autoLogoutMin = 15; // idle sign-out is on by default; 0 = disabled explicitly

  Timer? _idle;
  DateTime _lastTouch = DateTime.now();

  Future<void> init() async {
    await Db.open();
    Guard.bind(can: can, username: () => '${user?['username'] ?? ''}');
    try {
      await Db.autoBackup();
    } catch (e, st) {
      AppLog.error('autoBackup', e, st); // never block startup because of a backup problem
    }
    await _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    lang = await Db.getSetting('lang', 'ar');
    switch (await Db.getSetting('theme_mode', 'system')) {
      case 'light':
        themeMode = ThemeMode.light;
      case 'dark':
        themeMode = ThemeMode.dark;
      default:
        themeMode = ThemeMode.system;
    }
    accent = (int.tryParse(await Db.getSetting('accent', '0')) ?? 0)
        .clamp(0, accentColors.length - 1)
        .toInt();
    fontScale = (double.tryParse(await Db.getSetting('font_scale', '1')) ?? 1.0)
        .clamp(0.85, 1.3)
        .toDouble();
    autoLogoutMin = int.tryParse(await Db.getSetting('auto_logout', '15')) ?? 15;
  }

  // ------------------------------------------------------------- preferences
  Future<void> setLang(String l) async {
    lang = l;
    await Db.setSetting('lang', l);
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode m) async {
    themeMode = m;
    await Db.setSetting('theme_mode', m == ThemeMode.light ? 'light' : (m == ThemeMode.dark ? 'dark' : 'system'));
    notifyListeners();
  }

  Future<void> setAccent(int i) async {
    accent = i;
    await Db.setSetting('accent', '$i');
    notifyListeners();
  }

  Future<void> setFontScale(double v) async {
    fontScale = v;
    await Db.setSetting('font_scale', '$v');
    notifyListeners();
  }

  Future<void> setAutoLogout(int minutes) async {
    autoLogoutMin = minutes < 0 ? 0 : minutes;
    await Db.setSetting('auto_logout', '$autoLogoutMin');
    _armIdle();
  }

  // ------------------------------------------------------------ inactivity
  /// Called on every pointer event; cheap (re-arms the timer at most once a second).
  void touch() {
    final now = DateTime.now();
    if (_idle != null && now.difference(_lastTouch).inMilliseconds < 1000) return;
    _lastTouch = now;
    _armIdle();
  }

  void _armIdle() {
    _idle?.cancel();
    _idle = null;
    if (user != null && autoLogoutMin > 0) {
      _idle = Timer(Duration(minutes: autoLogoutMin), logout);
    }
  }

  // ---------------------------------------------------------------- session
  Future<void> _failDelay(int n) =>
      Future<void>.delayed(Duration(milliseconds: 250 * (n > 5 ? 5 : n)));

  /// 5 wrong passwords lock the account for 15 minutes (even for the right password).
  Future<LoginResult> login(String username, String password) async {
    final u = username.trim();
    final r = await Db.db.query('user', where: 'username = ? AND active = 1', whereArgs: [u]);
    if (r.isEmpty) {
      final k = u.toLowerCase();
      _unknownFails[k] = (_unknownFails[k] ?? 0) + 1;
      await _failDelay(_unknownFails[k]!);
      await Db.logAudit(u, 'login_failed', 'user', null, 'unknown user');
      return const LoginResult(LoginStatus.bad);
    }
    final row = r.first;
    final id = (row['id'] as num).toInt();
    final until = parseTs(row['locked_until']);
    if (until != null && until.isAfter(DateTime.now())) {
      await Db.logAudit(u, 'login_failed', 'user', id, 'locked');
      return LoginResult(LoginStatus.locked, until.difference(DateTime.now()).inMinutes + 1);
    }
    final stored = '${row['password_hash']}';
    final ok = await Isolate.run(() => verifyPassword(password, stored)); // slow hash off the UI thread
    if (!ok) {
      final n = ((row['failed_attempts'] as num?) ?? 0).toInt() + 1;
      if (n >= maxAttempts) {
        final lockTs = DateTime.now().toUtc().add(const Duration(minutes: lockMinutes));
        await Db.db.update(
            'user',
            {
              'failed_attempts': 0,
              'locked_until': '${lockTs.toIso8601String().substring(0, 19)}Z',
            },
            where: 'id = ?',
            whereArgs: [id]);
        await Db.logAudit(u, 'login_failed', 'user', id, 'locked after $n attempts');
        return const LoginResult(LoginStatus.locked, lockMinutes);
      }
      await Db.db.update('user', {'failed_attempts': n}, where: 'id = ?', whereArgs: [id]);
      await Db.logAudit(u, 'login_failed', 'user', id, 'attempt $n');
      await _failDelay(n);
      return const LoginResult(LoginStatus.bad);
    }
    var hash = stored;
    if (isLegacyHash(stored)) {
      hash = await Isolate.run(() => hashPassword(password)); // upgrade old accounts silently
    }
    await Db.db.update(
        'user', {'failed_attempts': 0, 'locked_until': null, 'password_hash': hash},
        where: 'id = ?', whereArgs: [id]);
    _unknownFails.clear();
    // The hash never stays in memory for the session.
    user = Map<String, Object?>.of(row)
      ..remove('password_hash')
      ..['failed_attempts'] = 0;
    navIndex = 0;
    await Db.setSetting('last_user', u);
    await Db.logAudit(u, 'login', 'user', id);
    _armIdle();
    notifyListeners();
    return const LoginResult(LoginStatus.ok);
  }

  /// Returns null on success, otherwise a translation key.
  Future<String?> changePassword(String oldPw, String newPw) async {
    final u = user;
    if (u == null) return 'forbidden';
    final r = await Db.db.query('user', where: 'id = ?', whereArgs: [u['id']]);
    if (r.isEmpty) return 'forbidden';
    final stored = '${r.first['password_hash']}';
    final ok = await Isolate.run(() => verifyPassword(oldPw, stored));
    if (!ok) return 'wrong_password';
    final weak = passwordProblem(newPw, username: '${u['username']}');
    if (weak != null) return weak;
    final hash = await Isolate.run(() => hashPassword(newPw));
    await Db.db.update('user', {'password_hash': hash, 'must_change': 0},
        where: 'id = ?', whereArgs: [u['id']]);
    await Db.logAudit('${u['username']}', 'update', 'user', (u['id'] as num).toInt(), 'password');
    user = {...u, 'must_change': 0};
    notifyListeners();
    return null;
  }

  /// Called after the database was replaced by a backup.
  Future<void> afterRestore() async {
    await _loadPrefs();
    _idle?.cancel();
    user = null;
    navIndex = 0;
    notifyListeners();
  }

  void logout() {
    Db.clearViewed();
    _idle?.cancel();
    _idle = null;
    user = null;
    notifyListeners();
  }

  void setNav(int i) {
    navIndex = i;
    notifyListeners();
  }

  /// admin can do everything; other roles must be listed.
  bool can(List<String> roles) {
    final u = user;
    if (u == null) return false;
    return u['role'] == 'admin' || roles.contains(u['role']);
  }

  @override
  void dispose() {
    _idle?.cancel();
    super.dispose();
  }
}
