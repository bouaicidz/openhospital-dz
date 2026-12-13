const Map<String, String> _accents = {
  'à': 'a', 'â': 'a', 'ä': 'a', 'á': 'a', 'ã': 'a', 'ç': 'c',
  'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i',
  'ñ': 'n', 'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o',
  'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y', 'œ': 'oe', 'æ': 'ae',
};

/// Identity normalisation used for duplicate detection: lower case, no Latin accents,
/// no Arabic diacritics/tatweel, alef and yaa variants unified, punctuation and
/// repeated spaces collapsed ("Ben-Ali  " == "ben ali").
String normName(String? input) {
  var t = (input ?? '').toLowerCase();
  t = t.replaceAll(RegExp(r'[\u064B-\u065F\u0670\u0640]'), '');
  t = t.replaceAll(RegExp(r'[\u0622\u0623\u0625\u0671]'), '\u0627').replaceAll('\u0649', '\u064A');
  _accents.forEach((k, v) => t = t.replaceAll(k, v));
  t = t.replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();
  return t;
}
