// Pure-Dart locale-aware transaction amount parsing.
//
// This helper is intentionally dependency-free (no Flutter imports) so it can
// be unit tested with `dart test` / `flutter test`.
//
// Design notes:
// - The caller (autoTransactionsPageEmail.dart) keeps the existing
//   before/after substring extraction. This file only interprets the extracted
//   amount substring (or any short free-form amount snippet).
// - Grouping vs decimal is resolved structurally, not by device locale:
//   * both '.' and ',' present -> rightmost separator is the decimal one.
//   * single separator with exactly 3 trailing digits (and a short leading
//     group) -> grouping (e.g. "$ 12.500" -> 12500, "15,800" -> 15800).
//   * single separator otherwise -> decimal (e.g. "72,50" -> 72.50).
// - Currency evidence: letters/symbols are stripped and never used to infer a
//   currency. In particular "$" alone never selects a locale. A future caller
//   may pass surrounding text, but parsing here does not branch on it.
// - NBSP (U+00A0) / narrow NBSP (U+202F) between digits are grouping spaces
//   and are removed. Regular spaces split tokens: more than one numeric token
//   in the input returns null rather than guessing.
// - Leading Unicode minus signs and fully-parenthesized "(...)" denote
//   refunds (negative). Anything else malformed returns null.

/// Parses a free-form amount snippet into a double.
///
/// Returns null when there is no single unambiguous numeric value.
double? parseTransactionAmount(String rawInput) {
  String input = rawInput.trim();
  if (input.isEmpty) return null;

  // Normalize grouping spaces: NBSP, narrow NBSP, and other fixed spaces
  // between digits are grouping and can be dropped. Other occurrences become
  // a regular space (a token separator).
  input = _normalizeSpaces(input).trim();
  if (input.isEmpty) return null;

  bool isNegative = false;

  // Parenthesized refund: "(...)" wrapping the whole snippet.
  if (input.length >= 2 &&
      input.startsWith('(') &&
      input.endsWith(')')) {
    isNegative = true;
    input = input.substring(1, input.length - 1).trim();
    if (input.isEmpty) return null;
  }

  // Sign handling is resolved relative to the single numeric token (see
  // below): a dash in the prefix before the token (e.g. "-72.50",
  // "COP -72,300.00") or immediately after it ("72.50-"), or parens
  // wrapping the token, marks a refund. Dashes elsewhere in surrounding
  // prose (e.g. "E-card" after the amount) must not affect the sign.
  const dashChars = {
    '-', // U+002D hyphen-minus
    '‐', // hyphen
    '‑', // non-breaking hyphen
    '‒', // figure dash
    '–', // en dash
    '—', // em dash
    '―', // horizontal bar
    '−', // minus sign
    '⁃', // hyphen bullet
    '﹘', // small em dash
    '﹣', // small hyphen-minus
    '－', // fullwidth hyphen-minus
  };

  // Quick digit check: no digits at all -> null.
  bool hasDigit = false;
  for (int i = 0; i < input.length; i++) {
    final u = input.codeUnitAt(i);
    if (u >= 48 && u <= 57) {
      hasDigit = true;
      break;
    }
  }
  if (!hasDigit) return null;

  // Tokenize numeric candidates. Regular spaces separate tokens; NBSP forms
  // were already removed between digits above.
  final tokenPattern = RegExp(r'\d+(?:[.,]\d+)*');
  final matches = tokenPattern.allMatches(input).toList();
  if (matches.isEmpty) return null;

  // "Multiple values return null rather than guessing": more than one
  // numeric token in the isolated snippet is ambiguous.
  // Exception: ignore a token that is clearly not part of the amount only
  // when the caller passed surrounding prose? No — we must not guess.
  // The caller isolates the amount via before/after delimiters, so any
  // second token here is genuinely ambiguous.
  if (matches.length != 1) return null;

  String token = matches.first.group(0)!;

  // If the token itself was wrapped in parens in the original input, it is
  // a refund. Check the characters immediately around the match.
  final matchStart = matches.first.start;
  final matchEnd = matches.first.end;
  final before = matchStart > 0 ? input[matchStart - 1] : '';
  final after = matchEnd < input.length ? input[matchEnd] : '';
  if (before == '(' && after == ')') {
    isNegative = true;
  } else if (before == '(' || after == ')') {
    // Unbalanced paren adjacent to the number -> malformed.
    return null;
  }

  // Sign from dashes adjacent to the token only (prose elsewhere, e.g.
  // "E-card" after the amount, must not flip the sign).
  final prefix = input.substring(0, matchStart);
  final suffix = input.substring(matchEnd);
  bool dashInPrefix = false;
  for (int i = 0; i < prefix.length; i++) {
    if (dashChars.contains(prefix[i])) {
      dashInPrefix = true;
      break;
    }
  }
  // Prefix contains no digits (single token), so any dash there is a sign
  // (e.g. "-72.50", "COP -72.50", "- COP 72.50").
  if (dashInPrefix) isNegative = true;
  final suffixTrimmed = suffix.trimLeft();
  if (suffixTrimmed.isNotEmpty &&
      dashChars.contains(suffixTrimmed[0])) {
    // Trailing minus ("72.50-").
    isNegative = true;
  }

  // Reject tokens with leading/trailing separators (regex prevents most,
  // but guard e.g. "12." handled by regex already; double separators like
  // "1,,234" produce two matches -> already null; "1..2" similar).
  if (token.startsWith('.') ||
      token.startsWith(',') ||
      token.endsWith('.') ||
      token.endsWith(',')) {
    return null;
  }

  final value = _parseSingleToken(token);
  if (value == null) return null;
  if (value.isNaN || value.isInfinite) return null;
  return isNegative ? -value.abs() : value.abs();
}

/// Extracts the amount window between [before] and [after] in [messageString]
/// and parses it with [parseTransactionAmount].
///
/// Pure-Dart: no device locale, no settings, no database. Marker matching is
/// byte-exact [String.indexOf] (case-sensitive, no NBSP/whitespace
/// normalization of markers). Never throws; degenerate cases return null
/// except for the one defined rule below:
/// * empty [before] anchors at position 0 (same as `indexOf("") == 0`);
/// * empty [after] means "to end of message" (a literal `indexOf("", start)`
///   would match at [start] and always yield an empty window, so the empty
///   marker is defined instead of left degenerate);
/// * absent markers (`indexOf` returning -1) or `end < start` yield null.
/// A window immediately wrapped in `(...)` in the original message (e.g.
/// `Refund (COP 72,300.00)` with before=`COP `, after=`)`) is a refund, so the
/// result is negated even though the parens sit outside the window.
double? extractTransactionAmount(
    String messageString, String before, String after) {
  final int startIndex;
  if (before.isEmpty) {
    startIndex = 0;
  } else {
    final int found = messageString.indexOf(before);
    if (found == -1) return null;
    startIndex = found + before.length;
  }
  final int endIndex;
  if (after.isEmpty) {
    endIndex = messageString.length;
  } else {
    final int found = messageString.indexOf(after, startIndex);
    if (found == -1) return null;
    endIndex = found;
  }
  if (endIndex < startIndex) return null;
  final String window = messageString.substring(startIndex, endIndex);
  final double? value = parseTransactionAmount(window);
  if (value == null) return null;
  if (value == 0.0) return 0.0;
  // Parenthesized in the original message but (partly) outside the window:
  // the open paren may sit immediately before the window itself (e.g. the
  // window starts right after it) or immediately before the matched
  // before-marker (e.g. `Refund (COP 72,300.00)` with before=`COP `), or the
  // before-marker itself may open the paren. Only immediate adjacency counts;
  // prose parens elsewhere never flip the sign.
  final int boStart = startIndex - before.length;
  if (endIndex < messageString.length && messageString[endIndex] == ')') {
    final bool openAdjacentToWindow =
        startIndex > 0 && messageString[startIndex - 1] == '(';
    final bool openAdjacentToMarker =
        boStart > 0 && messageString[boStart - 1] == '(';
    if (openAdjacentToWindow ||
        openAdjacentToMarker ||
        before.startsWith('(')) {
      return -value.abs();
    }
  }
  return value;
}

String _normalizeSpaces(String input) {
  // Grouping spaces that should be dropped when between digits.
  const groupingSpaces = {'\u00A0', '\u202F', '\u2007', '\u2009'};
  final out = StringBuffer();
  for (int i = 0; i < input.length; i++) {
    final c = input[i];
    if (c == '\uFEFF') continue; // zero-width no-break space / BOM
    if (groupingSpaces.contains(c)) {
      final prevIsDigit = i > 0 && _isDigit(input[i - 1]);
      final nextIsDigit =
          i + 1 < input.length && _isDigit(input[i + 1]);
      if (prevIsDigit && nextIsDigit) {
        // grouping space between digits: drop it.
        continue;
      }
      out.write(' ');
      continue;
    }
    out.write(c);
  }
  return out.toString();
}

bool _isDigit(String c) {
  if (c.isEmpty) return false;
  final u = c.codeUnitAt(0);
  return u >= 48 && u <= 57;
}

double? _parseSingleToken(String token) {
  final hasDot = token.contains('.');
  final hasComma = token.contains(',');

  if (hasDot && hasComma) {
    final lastDot = token.lastIndexOf('.');
    final lastComma = token.lastIndexOf(',');
    final decimalSep = lastDot > lastComma ? '.' : ',';
    final groupingSep = decimalSep == '.' ? ',' : '.';
    // Only one decimal separator occurrence allowed (the last one); any
    // earlier occurrence of the decimal char must actually be grouping and
    // therefore the token is malformed (e.g. "1.234.56,78" mixes). Treat as
    // invalid rather than guessing.
    final parts = token.split(decimalSep);
    if (parts.length != 2) return null;
    final integerPart = parts[0];
    final fractionPart = parts[1];
    if (integerPart.isEmpty || fractionPart.isEmpty) return null;
    if (!_allDigitsOrGrouping(integerPart, groupingSep)) return null;
    if (!_isAllDigits(fractionPart)) return null;
    if (!_validGrouping(integerPart, groupingSep)) return null;
    // Fraction with grouping chars inside is invalid.
    if (fractionPart.contains('.') || fractionPart.contains(',')) {
      return null;
    }
    final normalized = integerPart.replaceAll(groupingSep, '') +
        '.' +
        fractionPart;
    return double.tryParse(normalized);
  }

  if (hasComma || hasDot) {
    final sep = hasComma ? ',' : '.';
    final occurrences = sep.allMatches(token).length;
    if (occurrences > 1) {
      // Multiple same separators -> must be grouping (e.g. "1,234,567").
      final parts = token.split(sep);
      if (parts.any((p) => p.isEmpty)) return null;
      if (parts.any((p) => !_isAllDigits(p))) return null;
      if (!_validGrouping(token, sep)) return null;
      return double.tryParse(token.replaceAll(sep, ''));
    }
    // Single separator: grouping when exactly 3 trailing digits and a
    // short leading group (1-3 digits); otherwise decimal.
    final idx = token.indexOf(sep);
    final before = token.substring(0, idx);
    final after = token.substring(idx + 1);
    if (before.isEmpty || after.isEmpty) return null;
    if (!_isAllDigits(before) || !_isAllDigits(after)) return null;
    if (after.length == 3 && before.length >= 1 && before.length <= 3) {
      return double.tryParse(before + after);
    }
    return double.tryParse(before + '.' + after);
  }

  // Plain integer.
  if (!_isAllDigits(token)) return null;
  return double.tryParse(token);
}

bool _isAllDigits(String s) {
  if (s.isEmpty) return false;
  for (int i = 0; i < s.length; i++) {
    final u = s.codeUnitAt(i);
    if (u < 48 || u > 57) return false;
  }
  return true;
}

bool _allDigitsOrGrouping(String s, String groupingSep) {
  if (s.isEmpty) return false;
  for (int i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == groupingSep) continue;
    final u = s.codeUnitAt(i);
    if (u < 48 || u > 57) return false;
  }
  // No leading/trailing/consecutive grouping separators.
  if (s.startsWith(groupingSep) || s.endsWith(groupingSep)) return false;
  if (s.contains(groupingSep + groupingSep)) return false;
  return true;
}

/// Validates grouping: first group 1-3 digits, subsequent groups exactly 3.
bool _validGrouping(String integerPart, String groupingSep) {
  if (!integerPart.contains(groupingSep)) return true;
  final groups = integerPart.split(groupingSep);
  if (groups.any((g) => g.isEmpty)) return false;
  if (groups.first.length < 1 || groups.first.length > 3) return false;
  for (int i = 1; i < groups.length; i++) {
    if (groups[i].length != 3) return false;
    if (!_isAllDigits(groups[i])) return false;
  }
  if (!_isAllDigits(groups.first)) return false;
  return true;
}
