# Locale lane — RESULT

Base: `9cfbe50c16d95429891d44faf5f2c77a3abdb93b` (Cashew main).
Branch: `fix/locale-amount-parsing`.
Worktree: `/home/santi/Work/cashew-pr/locale`.

## What was done

1. New pure-Dart helper `budget/lib/functions/transactionAmountParsing.dart`
   (no Flutter imports) exposing:
   - `double? parseTransactionAmount(String rawInput)` — interprets one
     isolated amount snippet;
   - `double? extractTransactionAmount(messageString, before, after)` — pure
     `(message, before, after)` entry point: byte-exact `indexOf` window
     extraction + `parseTransactionAmount` + message-level refund parens.
2. Minimal call-site delegation in `budget/lib/pages/autoTransactionsPageEmail.dart`:
   - Added `import 'package:budget/functions/transactionAmountParsing.dart';`
   - `getTransactionAmountFromEmail(message, before, after)` keeps its exact
     public name/signature and never-throws contract (try/catch → null); its
     body now delegates to `extractTransactionAmount`. Non-degenerate
     extraction semantics are unchanged (missing marker → null,
     `end < start` → null); the previously-degenerate empty after-marker is
     now defined as end-of-message (see rules).
   - No other files touched. No stored historical values migrated.
3. Focused regression test `budget/test/transactionAmountParsing_test.dart`
   (27 tests) covering the reviewer fixture table L-01…L-30 through the pure
   entry point, plus direct-helper behavior. The test imports only the
   dependency-free helper + `flutter_test` (no `appStateSettings`, database,
   or device locale).

## Parsing rules implemented

- Both `.` and `,` present: rightmost separator is the decimal one; the other
  must be well-formed grouping (first group 1–3 digits, rest exactly 3),
  else null (e.g. `1,234.56` → 1234.56, `1.234,56` → 1234.56, `1,23.45` → null).
- Single separator, multiple occurrences: must be well-formed grouping
  (`1,234,567` → 1234567), else null (`12.50.75` → null, `1,2,3.45` → null).
- Single separator, single occurrence: grouping iff exactly 3 trailing digits
  with a 1–3 digit leading group (`$ 12.500` → 12500, `15,800` → 15800,
  `1.234` → 1234 documented choice); otherwise decimal (`72,50` → 72.50,
  `72.50` → 72.50, `12.5` → 12.5).
- NBSP (U+00A0) / narrow NBSP (U+202F) / U+2007 / U+2009 between digits are
  grouping and dropped; regular spaces split tokens. Exactly one numeric token
  (`\d+(?:[.,]\d+)*`) is required — zero or ≥2 → null (no guessing). A raw
  envelope containing amount + card digits (`••1845`) therefore parses to null
  until marker isolation selects the window (pinned in test).
- Sign: full-string `(...)` → negative; token-adjacent `(...)` → negative,
  unbalanced paren → null; any Unicode dash in the prefix before the token or
  immediately after it (trailing minus) → negative. Dashes elsewhere in prose
  (e.g. `E-card` after the amount) do not affect sign. Message-level refund
  parens outside the window also negate when immediately adjacent to the
  window or the matched before-marker (`Refund (COP 72,300.00)` with
  before=`COP `, after=`)` → −72300.00).
- Currency: letters/symbols are ignored; no branch on currency is performed.
  In particular `$` alone never selects a locale — `$ 12.500` → 12500 comes
  purely from the structural grouping rule. Markers are byte-exact `indexOf`
  (case-sensitive, no NBSP normalization — L-26/L-27 pin null) — normalization
  applies only inside the numeric token.
- Extraction edge semantics (defined, pinned): empty before-marker anchors at
  0; empty after-marker means end-of-message; absent markers or
  `end < start` → null. Zero parses to `0.0` (not failure); large
  `999,999,999,999.99` stays finite.

## Verification (exact output)

Baseline (pre-existing, still present, NOT modified): `flutter pub get` in
`budget/` fails to resolve on stock `pubspec.yaml` because
`easy_localization ^3.0.7` (via SDK `flutter_localizations`) requires
`intl ^0.20.3` while `budget` pins `intl ^0.18.1`:

```
Resolving dependencies...
Because easy_localization >=3.0.0-nullsafety depends on flutter_localizations from sdk which depends on intl ^0.20.3, easy_localization >=3.0.0-nullsafety requires intl ^0.20.3.
So, because budget depends on both intl ^0.18.1 and easy_localization ^3.0.7, version solving failed.
```

To run the real committed test file, an EPHEMERAL override was used and then
fully reverted: `intl` bumped to `^0.20.3` only in the working tree,
`flutter pub get` → `Got dependencies!`, then `budget/pubspec.yaml`,
`budget/pubspec.lock`, and the tool-modified `budget/analysis_options.yaml`
were restored via `git checkout` (byte-identical to HEAD; final `git status`
shows only the three lane files + RESULT.md). No pubspec change is committed.

Real `flutter test test/transactionAmountParsing_test.dart` with the override
— ALL 27 TESTS PASSED:

```
00:00 +27: All tests passed!
```

(full per-test lines: L-01 E-card dash not negating, L-02, L-03/L-17,
L-04/L-05, L-06/L-07, L-08/L-09 NBSP, L-10 leading minus, L-11 parenthesized
COP refund, L-12 multi-value reject, L-13 empty-before, L-14 empty-after,
L-15 missing markers, L-16 end<start, L-18 COP+$ grouping, L-19 documented
rightmost-decimal rule, L-20 decimal, L-21/L-22 documented grouping choice,
L-23 no digits, L-24/L-25 malformed, L-26 byte-exact NBSP marker,
L-27 case-sensitive, L-28 missing after-marker, L-29 large finite,
L-30 zero, plus 2 direct-helper groups.)

`dart analyze` on touched files with resolution available:

```
Analyzing transactionAmountParsing.dart, transactionAmountParsing_test.dart, autoTransactionsPageEmail.dart...
   info - .../autoTransactionsPageEmail.dart:25:1 - 'package:flutter/material.dart' is deprecated ... (pre-existing)
   info - .../autoTransactionsPageEmail.dart:959:28 - 'withOpacity' is deprecated ... (pre-existing)
   info - .../autoTransactionsPageEmail.dart:964:32 - 'withOpacity' is deprecated ... (pre-existing)
3 issues found.
```

Zero issues in the new helper and test; the 3 infos are pre-existing
deprecations on untouched lines (none is from this lane).

Standalone `dart` harnesses (helper copied to /tmp, no packages) also pass:
31/31 reviewer fixtures (L-01…L-30 + envelope-with-card-digits → null) and
the original 18 contract examples + 17 edge cases. During this round a real
bug was caught and fixed: L-11 initially returned +72300 because the refund
paren sits before the before-marker rather than the window — the wrap check
now also covers marker-adjacent parens. No device test was fabricated.

## Files changed

- `budget/lib/functions/transactionAmountParsing.dart` (new: parse +
  extract entry point)
- `budget/lib/pages/autoTransactionsPageEmail.dart` (import + delegate;
  name/signature/never-throws preserved)
- `budget/test/transactionAmountParsing_test.dart` (new: 27 reviewer-fixture
  tests via the pure entry point)

## What was NOT done / limits

- No device or Gmail/notification integration test (no credentials, per rules).
- No migration of stored historical values.
- No pubspec/intl fix committed (out of lane; baseline conflict reported above
  and override reverted; `budget/.dart_tool` remains gitignored build output).
