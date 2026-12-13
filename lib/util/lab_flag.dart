/// Compares a lab result with its reference range.
/// Returns 'H' (high), 'L' (low) or null (normal / cannot tell).
/// Understands "0.70 - 1.10 g/L", "< 5.7 %", "> 0.40 g/L" and sex-specific
/// ranges such as "H : 13 - 17 / F : 12 - 16 g/dL" (needs [sex] = 'M' or 'F').
String? labFlag(String? result, String? range, {String? sex}) {
  if (result == null || range == null) return null;
  final res = _clean(result);
  var rng = _clean(range);
  if (res.isEmpty || rng.isEmpty) return null;

  final number = RegExp(r'-?\d+(?:\.\d+)?').firstMatch(res);
  if (number == null) return null;
  final v = double.tryParse(number.group(0)!);
  if (v == null) return null;

  if (rng.contains('/') && RegExp(r'[HF]\s*:').hasMatch(rng)) {
    if (sex != 'M' && sex != 'F') return null;
    final key = sex == 'M' ? 'H' : 'F';
    final m = RegExp('$key\\s*:\\s*([^/]+)').firstMatch(rng);
    if (m == null) return null;
    rng = m.group(1)!;
  }

  final between =
      RegExp(r'(-?\d+(?:\.\d+)?)\s*-\s*(-?\d+(?:\.\d+)?)').firstMatch(rng);
  if (between != null) {
    final lo = double.tryParse(between.group(1)!);
    final hi = double.tryParse(between.group(2)!);
    if (lo == null || hi == null) return null;
    if (v < lo) return 'L';
    if (v > hi) return 'H';
    return null;
  }
  final lt = RegExp(r'<\s*(\d+(?:\.\d+)?)').firstMatch(rng);
  if (lt != null) {
    final hi = double.tryParse(lt.group(1)!);
    return (hi != null && v >= hi) ? 'H' : null;
  }
  final gt = RegExp(r'>\s*(\d+(?:\.\d+)?)').firstMatch(rng);
  if (gt != null) {
    final lo = double.tryParse(gt.group(1)!);
    return (lo != null && v <= lo) ? 'L' : null;
  }
  return null;
}

/// "4 000" -> "4000", "1,5" -> "1.5".
String _clean(String s) => s
    .trim()
    .replaceAllMapped(RegExp(r'(\d)\s(?=\d{3}(?!\d))'), (m) => m.group(1)!)
    .replaceAll(',', '.');
