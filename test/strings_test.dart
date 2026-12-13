import 'package:flutter_test/flutter_test.dart';
import 'package:openhospital_dz/l10n/strings.dart';

void main() {
  test('every key has a non-empty Arabic, French and English text', () {
    stringTable.forEach((key, v) {
      expect(v.length, 3, reason: key);
      for (var i = 0; i < 3; i++) {
        expect(v[i].trim().isNotEmpty, isTrue, reason: '$key[$i]');
      }
    });
  });

  test('placeholders like {m} are identical in the three languages', () {
    final re = RegExp(r'\{[a-z]+\}');
    stringTable.forEach((key, v) {
      final sets = v.map((t) => re.allMatches(t).map((m) => m.group(0)).toSet()).toList();
      expect(sets[0], sets[1], reason: key);
      expect(sets[1], sets[2], reason: key);
    });
  });
}
