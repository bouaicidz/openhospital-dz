import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// PBKDF2-HMAC-SHA256 password hashing with a random salt per user.
/// Stored format: pbkdf2$<iterations>$<salt base64>$<hash base64>
/// (hashes written by versions <= 2.5 are plain salted SHA-256 hex; they are
/// accepted once and upgraded at the next successful sign-in).
const int pbkdf2Iterations = 100000;

List<int> pbkdf2Sha256(List<int> password, List<int> salt, int iterations, int length) {
  final hmac = Hmac(sha256, password);
  final blocks = (length / 32).ceil();
  final out = <int>[];
  for (var i = 1; i <= blocks; i++) {
    var u = hmac
        .convert([...salt, (i >> 24) & 0xff, (i >> 16) & 0xff, (i >> 8) & 0xff, i & 0xff])
        .bytes;
    final t = List<int>.from(u);
    for (var j = 1; j < iterations; j++) {
      u = hmac.convert(u).bytes;
      for (var k = 0; k < t.length; k++) {
        t[k] ^= u[k];
      }
    }
    out.addAll(t);
  }
  return out.sublist(0, length);
}

List<int> _randomBytes(int n) {
  final r = Random.secure();
  return List<int>.generate(n, (_) => r.nextInt(256));
}

String hashPassword(String plain, {List<int>? salt, int iterations = pbkdf2Iterations}) {
  final s = salt ?? _randomBytes(16);
  final dk = pbkdf2Sha256(utf8.encode(plain), s, iterations, 32);
  return 'pbkdf2\$$iterations\$${base64.encode(s)}\$${base64.encode(dk)}';
}

/// Hash format of versions <= 2.5 (kept only to recognise old accounts).
String legacyHash(String plain) => sha256.convert(utf8.encode('ohdz::$plain')).toString();

bool isLegacyHash(String stored) => !stored.startsWith('pbkdf2\$');

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

bool verifyPassword(String plain, String stored) {
  if (!isLegacyHash(stored)) {
    final parts = stored.split('\$');
    if (parts.length != 4) return false;
    final it = int.tryParse(parts[1]);
    if (it == null || it < 1) return false;
    try {
      final salt = base64.decode(parts[2]);
      final expected = base64.decode(parts[3]);
      return _constantTimeEquals(
          pbkdf2Sha256(utf8.encode(plain), salt, it, expected.length), expected);
    } on FormatException {
      return false;
    }
  }
  return _constantTimeEquals(utf8.encode(legacyHash(plain)), utf8.encode(stored));
}

const Set<String> _common = {
  'admin123', 'administrator', 'password', 'password1', 'password123', 'motdepasse',
  'motdepasse1', '1234567890', '0123456789', '12345678910', 'azertyuiop', 'azerty1234',
  'qwertyuiop', 'qwerty1234', 'algerie123', 'hopital123', 'clinique123', 'bismillah1',
  'openhospital', 'openhospitaldz', 'changeme123', '0000000000', '1111111111',
};

/// Returns 'password_weak' when the password does not satisfy the policy, otherwise null.
/// Policy: at least 10 characters, not a well-known password, not the user name,
/// not a single repeated character.
String? passwordProblem(String pw, {String? username}) {
  final p = pw.trim();
  if (pw.length < 10) return 'password_weak';
  final low = p.toLowerCase();
  if (_common.contains(low)) return 'password_weak';
  if (username != null && username.isNotEmpty && low.contains(username.toLowerCase())) {
    return 'password_weak';
  }
  if (RegExp(r'^(.)\1+$').hasMatch(p)) return 'password_weak';
  return null;
}
