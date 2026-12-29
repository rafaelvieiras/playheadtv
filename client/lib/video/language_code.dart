// Language tags as the rest of the app expects them. Stream rules (audio and
// subtitle language, `por`, `eng`, `pt*`) are authored against the three-letter
// tag a container carries, which is what libmdk reports. ExoPlayer (Media3)
// instead normalizes to the shortest ISO 639-1 form (`pt`, `en`, `pt-BR`), so
// its engine maps back here: the same file then resolves to the same track no
// matter which engine plays it.
//
// Three-letter codes follow the ISO 639-2/B ("bibliographic") variant, the one
// Matroska and mkvmerge write (`fre`, `ger`, `chi`), not the /T variant.

const Map<String, String> _twoToThree = {
  'ar': 'ara', 'bg': 'bul', 'bn': 'ben', 'bo': 'tib', 'ca': 'cat', 'cs': 'cze',
  'cy': 'wel', 'da': 'dan', 'de': 'ger', 'el': 'gre', 'en': 'eng', 'es': 'spa',
  'et': 'est', 'eu': 'baq', 'fa': 'per', 'fi': 'fin', 'fr': 'fre', 'he': 'heb',
  'hi': 'hin', 'hr': 'hrv', 'hu': 'hun', 'hy': 'arm', 'id': 'ind', 'is': 'ice',
  'it': 'ita', 'ja': 'jpn', 'ka': 'geo', 'ko': 'kor', 'lt': 'lit', 'lv': 'lav',
  'mi': 'mao', 'mk': 'mac', 'ms': 'may', 'my': 'bur', 'nb': 'nob', 'nl': 'dut',
  'no': 'nor', 'pl': 'pol', 'pt': 'por', 'ro': 'rum', 'ru': 'rus', 'sk': 'slo',
  'sl': 'slv', 'sq': 'alb', 'sr': 'srp', 'sv': 'swe', 'ta': 'tam', 'te': 'tel',
  'th': 'tha', 'tr': 'tur', 'uk': 'ukr', 'vi': 'vie', 'zh': 'chi',
};

// The /T spellings that differ from /B, folded onto /B.
const Map<String, String> _terminologicToBibliographic = {
  'bod': 'tib', 'ces': 'cze', 'cym': 'wel', 'deu': 'ger', 'ell': 'gre',
  'eus': 'baq', 'fas': 'per', 'fra': 'fre', 'hye': 'arm', 'isl': 'ice',
  'kat': 'geo', 'mkd': 'mac', 'mri': 'mao', 'msa': 'may', 'mya': 'bur',
  'nld': 'dut', 'ron': 'rum', 'slk': 'slo', 'sqi': 'alb', 'zho': 'chi',
};

/// Maps [tag] (`pt`, `pt-BR`, `por`, `deu`, ...) to the lowercase three-letter
/// ISO 639-2/B code a container carries. A region or script suffix is dropped.
/// An unknown tag is returned lowercased; an absent one, or `und`
/// (undetermined), is null: "no language", as libmdk reports it.
String? canonicalLanguage(String? tag) {
  if (tag == null) return null;
  final base = tag.trim().toLowerCase().split(RegExp('[-_]')).first;
  if (base.isEmpty || base == 'und') return null;
  return _twoToThree[base] ?? _terminologicToBibliographic[base] ?? base;
}

// English display names for the ISO 639-2/B codes the rest of the app uses
// (see [canonicalLanguage]). Only the common languages are listed; anything
// else falls back to the code itself rather than inventing a name.
const Map<String, String> _displayNames = {
  'alb': 'Albanian', 'ara': 'Arabic', 'arm': 'Armenian', 'baq': 'Basque',
  'bel': 'Belarusian', 'ben': 'Bengali', 'bos': 'Bosnian', 'bul': 'Bulgarian',
  'cat': 'Catalan', 'chi': 'Chinese', 'cze': 'Czech', 'dan': 'Danish',
  'dut': 'Dutch', 'eng': 'English', 'est': 'Estonian', 'fin': 'Finnish',
  'fre': 'French', 'geo': 'Georgian', 'ger': 'German', 'gre': 'Greek',
  'heb': 'Hebrew', 'hin': 'Hindi', 'hrv': 'Croatian', 'hun': 'Hungarian',
  'ice': 'Icelandic', 'ind': 'Indonesian', 'ita': 'Italian', 'jpn': 'Japanese',
  'kaz': 'Kazakh', 'kor': 'Korean', 'lat': 'Latin', 'lav': 'Latvian',
  'lit': 'Lithuanian', 'mac': 'Macedonian', 'may': 'Malay', 'nor': 'Norwegian',
  'per': 'Persian', 'pol': 'Polish', 'por': 'Portuguese', 'rum': 'Romanian',
  'rus': 'Russian', 'slo': 'Slovak', 'slv': 'Slovenian', 'spa': 'Spanish',
  'srp': 'Serbian', 'swe': 'Swedish', 'tam': 'Tamil', 'tel': 'Telugu',
  'tgl': 'Tagalog', 'tha': 'Thai', 'tib': 'Tibetan', 'tur': 'Turkish',
  'ukr': 'Ukrainian', 'urd': 'Urdu', 'vie': 'Vietnamese', 'wel': 'Welsh',
};

/// A readable language label for a track: `Portuguese (por)` when the code is
/// known, the code itself otherwise, and null when the track has no language.
/// Keeping the code in parentheses makes the label searchable and recognizable
/// to viewers who know the tag the stream rules use.
String? languageDisplayLabel(String? tag) {
  final code = canonicalLanguage(tag);
  if (code == null) return null;
  final name = _displayNames[code];
  return name == null ? code : '$name ($code)';
}
