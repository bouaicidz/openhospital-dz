const Map<String, String> _acc = {
  'à': 'a', 'â': 'a', 'ä': 'a', 'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
  'î': 'i', 'ï': 'i', 'ô': 'o', 'ö': 'o', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ç': 'c',
};

String _n(String s) {
  var t = s.toLowerCase();
  _acc.forEach((k, v) => t = t.replaceAll(k, v));
  return t.replaceAll(RegExp(r'[^a-z0-9\u0600-\u06FF ]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Allergy classes: words a patient may declare -> names of drugs that belong to the class.
const List<(List<String>, List<String>)> _groups = [
  (['penicilline', 'penicillin', 'betalactamine', 'beta lactamine', 'amoxicilline', 'ampicilline', 'بنسلين'],
      ['amoxicilline', 'ampicilline', 'penicilline', 'oxacilline', 'piperacilline', 'clavulanique', 'augmentin']),
  (['sulfamide', 'sulfonamide', 'sulfa', 'cotrimoxazole', 'bactrim'],
      ['sulfamethoxazole', 'trimethoprime', 'cotrimoxazole', 'bactrim']),
  (['ains', 'nsaid', 'anti inflammatoire', 'antiinflammatoire'],
      ['ibuprofene', 'diclofenac', 'aspirine', 'acetylsalicylique', 'ketoprofene', 'naproxene', 'indometacine']),
  (['aspirine', 'aspirin', 'acide acetylsalicylique'], ['aspirine', 'acetylsalicylique']),
  (['macrolide', 'erythromycine', 'azithromycine', 'clarithromycine'],
      ['azithromycine', 'erythromycine', 'clarithromycine']),
  (['quinolone', 'fluoroquinolone', 'ciprofloxacine', 'ofloxacine', 'levofloxacine'],
      ['ciprofloxacine', 'ofloxacine', 'levofloxacine']),
  (['paracetamol', 'acetaminophene'], ['paracetamol']),
  (['iode', 'povidone'], ['povidone', 'iode']),
  (['lidocaine', 'xylocaine'], ['lidocaine']),
];

/// Returns the declared allergy that matches [medicineName] (same substance or same
/// class), or null. This is a safety net, not a drug-interaction database.
String? allergyWarning(String? allergies, String medicineName) {
  if (allergies == null || allergies.trim().isEmpty || medicineName.trim().isEmpty) return null;
  final drug = _n(medicineName);
  final firstWord = drug.split(' ').first;
  for (final raw in allergies.split(RegExp(r'[,;/\n]+|\bet\b|\band\b'))) {
    final a = raw.trim();
    final na = _n(a);
    if (na.length < 3) continue;
    if ((na.length >= 4 && drug.contains(na)) || (firstWord.length >= 5 && na.contains(firstWord))) {
      return a;
    }
    for (final g in _groups) {
      final hit = g.$1.any((t) => na.contains(t) || (na.length >= 4 && t.contains(na)));
      if (hit && g.$2.any(drug.contains)) return a;
    }
  }
  return null;
}
