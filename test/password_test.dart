import 'package:flutter_test/flutter_test.dart';
import 'package:openhospital_dz/util/password.dart';
import 'dart:convert';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('PBKDF2-HMAC-SHA256', () {
    test('vector, 1 iteration(s)', () {
      expect(hex(pbkdf2Sha256(utf8.encode('password'), utf8.encode('salt'), 1, 32)),
          '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b');
    });
    test('vector, 2 iteration(s)', () {
      expect(hex(pbkdf2Sha256(utf8.encode('password'), utf8.encode('salt'), 2, 32)),
          'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43');
    });
    test('vector, 4096 iteration(s)', () {
      expect(hex(pbkdf2Sha256(utf8.encode('password'), utf8.encode('salt'), 4096, 32)),
          'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a');
    });
    test('hash / verify round trip with a random salt', () {
      final a = hashPassword('Correct horse 1', iterations: 1000);
      final b = hashPassword('Correct horse 1', iterations: 1000);
      expect(a == b, isFalse); // different salts
      expect(verifyPassword('Correct horse 1', a), isTrue);
      expect(verifyPassword('Correct horse 2', a), isFalse);
    });
    test('legacy hashes still verify (and are recognised for upgrade)', () {
      final old = legacyHash('admin123');
      expect(isLegacyHash(old), isTrue);
      expect(verifyPassword('admin123', old), isTrue);
      expect(verifyPassword('admin124', old), isFalse);
    });
    test('policy', () {
      expect(passwordProblem('short'), 'password_weak');
      expect(passwordProblem('admin123'), 'password_weak');
      expect(passwordProblem('aaaaaaaaaaaa'), 'password_weak');
      expect(passwordProblem('Clinique Blida 2026!'), isNull);
      expect(passwordProblem('bouaici-secret-1', username: 'bouaici'), 'password_weak');
    });
  });
}
