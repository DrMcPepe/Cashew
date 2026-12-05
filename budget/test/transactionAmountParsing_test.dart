import 'package:budget/functions/transactionAmountParsing.dart';
import 'package:flutter_test/flutter_test.dart';

// Reviewer fixture set (review-fixtures.md section 1.2 + section 5 minimal
// acceptance set). All cases go through the pure (message, before, after)
// entry point `extractTransactionAmount`, which is exactly what the preserved
// `getTransactionAmountFromEmail` delegates to in production.
//
// Purity note: this file imports only the dependency-free helper and
// flutter_test — no appStateSettings, no database, no Platform.localeName,
// no getDecimalSeparator(). Parsing is structural, never device-locale.
//
// IDs below match the fixture table: L-01..L-30.

void main() {
  group('locale acceptance fixtures L-01..L-30', () {
    test('L-01 contract example, E-card dash must not negate', () {
      expect(
        extractTransactionAmount(
          'COP 72,300.00 with E-card Mastercard ••1845',
          'COP ',
          ' with',
        ),
        closeTo(72300.00, 0.001),
      );
    });

    test('L-02 second contract example', () {
      expect(
        extractTransactionAmount(
          'COP 15,800.00 with E-card Mastercard ••1845',
          'COP ',
          ' with',
        ),
        closeTo(15800.00, 0.001),
      );
    });

    test('L-03 dot-grouped Latin; L-17 dollar alone selects no currency', () {
      // "$ 12.500" is 12500 by the structural 3-trailing-digit grouping rule,
      // not by any USD assumption.
      expect(extractTransactionAmount('Total \$ 12.500', 'Total \$ ', ''),
          closeTo(12500, 0.001));
      expect(extractTransactionAmount('\$ 12.500', '\$ ', ''),
          closeTo(12500, 0.001));
    });

    test('L-04 dot-group + comma-decimal vs L-05 comma-group + dot-decimal', () {
      expect(extractTransactionAmount('Betrag: 1.234,56 EUR', 'Betrag: ', ' EUR'),
          closeTo(1234.56, 0.001));
      expect(extractTransactionAmount('Total: 1,234.56 USD', 'Total: ', ' USD'),
          closeTo(1234.56, 0.001));
    });

    test('L-06 bare decimal comma and L-07 bare decimal dot agree', () {
      expect(extractTransactionAmount('Valor 72,50', 'Valor ', ''),
          closeTo(72.50, 0.001));
      expect(extractTransactionAmount('Valor 72.50', 'Valor ', ''),
          closeTo(72.50, 0.001));
    });

    test('L-08 NBSP and L-09 narrow NBSP as grouping with decimal comma', () {
      expect(extractTransactionAmount('Pago 72 300,50', 'Pago ', ''),
          closeTo(72300.50, 0.001));
      expect(extractTransactionAmount('Pago 72 300,50', 'Pago ', ''),
          closeTo(72300.50, 0.001));
    });

    test('L-10 leading minus inside window', () {
      expect(
        extractTransactionAmount(
          'R24 CREPESYWAFFLES LAS COP -72,300.00 ••1845',
          'COP ',
          ' •',
        ),
        closeTo(-72300.00, 0.001),
      );
    });

    test('L-11 parenthesized amount with COP prefix is a refund', () {
      expect(
        extractTransactionAmount(
          'Refund (COP 72,300.00) processed',
          'COP ',
          ')',
        ),
        closeTo(-72300.00, 0.001),
      );
    });

    test('L-12 two values in one window are rejected, not first-matched', () {
      expect(extractTransactionAmount('Amounts 12.50 and 45.00 due',
          'Amounts ', ' due'), isNull);
    });

    test('L-13 empty before-marker anchors at 0 (defined, pinned)', () {
      expect(extractTransactionAmount('COP 72,300.00 end', '', ' end'),
          closeTo(72300.00, 0.001));
    });

    test('L-14 empty after-marker means end of message (defined, pinned)', () {
      expect(extractTransactionAmount('COP 72,300.00', 'COP ', ''),
          closeTo(72300.00, 0.001));
    });

    test('L-15 missing markers return null, never throw', () {
      expect(
          extractTransactionAmount('Total 12.50', 'Missing', 'X'), isNull);
    });

    test('L-16 after-marker before before-marker returns null', () {
      expect(extractTransactionAmount('COP 72,300.00', '00', 'COP'), isNull);
    });

    test('L-18 explicit COP token with dollar grouping', () {
      expect(extractTransactionAmount('COP \$ 12.500', 'COP \$ ', ''),
          closeTo(12500, 0.001));
    });

    test('L-19 ambiguous both-separator form follows documented rule', () {
      // Rightmost separator is decimal: 72.500,00 -> 72500.00 (never 72.5).
      expect(extractTransactionAmount('72.500,00', '', ''),
          closeTo(72500.00, 0.001));
    });

    test('L-20 single separator with short fraction is decimal', () {
      expect(extractTransactionAmount('12.5', '', ''), closeTo(12.5, 0.001));
    });

    test('L-21/L-22 3-digit ambiguity is a documented grouping choice', () {
      expect(extractTransactionAmount('1.234', '', ''), closeTo(1234, 0.001));
      expect(extractTransactionAmount('12,500', '', ''), closeTo(12500, 0.001));
    });

    test('L-23 no digits returns null', () {
      expect(extractTransactionAmount('Amount: abc', 'Amount: ', ''), isNull);
    });

    test('L-24 malformed double separator returns null', () {
      expect(
          extractTransactionAmount('Amount: 12.50.75', 'Amount: ', ''), isNull);
    });

    test('L-25 malformed grouping returns null', () {
      expect(
          extractTransactionAmount('Amount: 1,2,3.45', 'Amount: ', ''), isNull);
    });

    test('L-26 markers are byte-exact: NBSP in message vs space marker', () {
      // Marker matching is plain indexOf with no whitespace normalization,
      // so "COP " (U+0020) does not match "COP\u00A0" -> null, pinned.
      expect(
          extractTransactionAmount(
              'COP 72,300.00 with E-card', 'COP ', ' with'),
          isNull);
    });

    test('L-27 markers are case-sensitive', () {
      expect(
          extractTransactionAmount(
              'total COP 72,300.00', 'cop ', ' with'),
          isNull);
    });

    test('L-28 missing after-marker returns null, not first amount', () {
      expect(
          extractTransactionAmount(
              'COP 72,300.00 COP 15,800.00', 'COP ', ' •'),
          isNull);
    });

    test('L-29 large valid number stays finite', () {
      final double? value = extractTransactionAmount(
          'COP 999,999,999,999.99 big', 'COP ', ' big');
      expect(value, isNotNull);
      expect(value!, closeTo(999999999999.99, 0.01));
      expect(value.isFinite, isTrue);
    });

    test('L-30 zero parses (falsy 0.0 is not failure)', () {
      final double? value =
          extractTransactionAmount('COP 0.00 free', 'COP ', ' free');
      expect(value, isNotNull);
      expect(value, equals(0.0));
    });
  });

  group('pure helper direct behavior', () {
    test('card suffix outside the window must not leak into the parse', () {
      // The raw envelope holds two numeric tokens (amount + card digits),
      // so the context-free parse refuses to guess...
      expect(
          parseTransactionAmount(
              'COP 72,300.00 with E-card Mastercard ••1845'),
          isNull);
      // ...while marker isolation recovers the amount.
      expect(
          extractTransactionAmount(
              'COP 72,300.00 with E-card Mastercard ••1845', 'COP ', ' with'),
          closeTo(72300.00, 0.001));
    });

    test('parsing is deterministic and locale-independent', () {
      expect(parseTransactionAmount('1.234,56'),
          parseTransactionAmount('1.234,56'));
      expect(parseTransactionAmount('72,50'), closeTo(72.5, 0.001));
      expect(parseTransactionAmount('-72.50'), closeTo(-72.5, 0.001));
      expect(parseTransactionAmount('(72.50)'), closeTo(-72.5, 0.001));
    });
  });
}
