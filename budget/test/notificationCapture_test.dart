// Pure unit tests for notification capture normalization/dedup.
// No Flutter or plugin imports: covers lib/functions/notificationCapture.dart.
// Fixture IDs reference review-fixtures.md §2.2 (W-01…W-15).
import 'package:budget/functions/notificationCapture.dart';
import 'package:flutter_test/flutter_test.dart';

const String walletTitle = 'R24 CREPESYWAFFLES LAS';
const String walletContent72300 =
    'COP 72,300.00 with E-card Mastercard ••1845';
const String walletContent15800 =
    'COP 15,800.00 with E-card Mastercard ••1845';

void main() {
  group('shouldQueueNotification', () {
    test('W-02: live wallet tap is processed', () {
      expect(
        shouldQueueNotification(
          hasRemoved: false,
          onGoing: false,
          packageName: walletNfcPackageName,
          title: walletTitle,
          content: walletContent72300,
        ),
        NotificationDecision.process,
      );
    });

    test('W-01: removed (dismissed) events are skipped', () {
      expect(
        shouldQueueNotification(
          hasRemoved: true,
          onGoing: false,
          packageName: walletNfcPackageName,
          title: walletTitle,
          content: walletContent72300,
        ),
        NotificationDecision.skippedRemoved,
      );
    });

    test('ongoing notifications are skipped', () {
      expect(
        shouldQueueNotification(
          hasRemoved: false,
          onGoing: true,
          packageName: walletNfcPackageName,
          title: walletTitle,
          content: walletContent72300,
        ),
        NotificationDecision.skippedOngoing,
      );
    });

    test('W-14: null/blank title and content are rejected, never "null"', () {
      expect(
        shouldQueueNotification(
            hasRemoved: false, onGoing: false, title: '  ', content: ''),
        NotificationDecision.skippedEmpty,
      );
      expect(
        shouldQueueNotification(
            hasRemoved: false, onGoing: false, title: null, content: null),
        NotificationDecision.skippedEmpty,
      );
      final String message = buildNotificationMessageString(
        packageName: walletNfcPackageName,
        hasRemoved: false,
        title: null,
        content: null,
      );
      expect(message, isNot(contains('null')));
    });

    test('removed wins over ongoing/empty', () {
      expect(
        shouldQueueNotification(
            hasRemoved: true, onGoing: true, title: '', content: ''),
        NotificationDecision.skippedRemoved,
      );
    });

    test('W-06: default (unset) allowlist preserves existing templates', () {
      // No allowlist configured -> every package still processed, so no
      // working user template is silently blocked.
      expect(
        shouldQueueNotification(
          hasRemoved: false,
          onGoing: false,
          packageName: 'com.other.bank',
          title: walletTitle,
          content: walletContent72300,
        ),
        NotificationDecision.process,
      );
    });

    test('configured allowlist blocks other packages, keeps listed ones', () {
      const List<String> allowlist = <String>[walletNfcPackageName];
      expect(
        shouldQueueNotification(
          hasRemoved: false,
          onGoing: false,
          packageName: walletNfcPackageName,
          allowlist: allowlist,
          title: walletTitle,
          content: walletContent72300,
        ),
        NotificationDecision.process,
      );
      expect(
        shouldQueueNotification(
          hasRemoved: false,
          onGoing: false,
          packageName: 'com.other.bank',
          allowlist: allowlist,
          title: walletTitle,
          content: walletContent72300,
        ),
        NotificationDecision.skippedPackageNotAllowed,
      );
    });
  });

  group('parsePackageAllowlist', () {
    test('null and blank values mean allow-all (null)', () {
      expect(parsePackageAllowlist(null), isNull);
      expect(parsePackageAllowlist('   '), isNull);
      expect(parsePackageAllowlist(<String>[]), isNull);
      expect(parsePackageAllowlist(<String>['  ']), isNull);
      expect(parsePackageAllowlist(42), isNull);
    });

    test('single string becomes a one-entry list', () {
      expect(parsePackageAllowlist(walletNfcPackageName),
          <String>[walletNfcPackageName]);
    });

    test('lists drop blank entries but keep the rest', () {
      expect(
        parsePackageAllowlist(<String>['  ', walletNfcPackageName, '']),
        <String>[walletNfcPackageName],
      );
    });
  });

  group('isPackageAllowed', () {
    test('null/empty allowlist allows everything (no silent blocking)', () {
      expect(isPackageAllowed('com.other.bank', null), isTrue);
      expect(isPackageAllowed('com.other.bank', <String>[]), isTrue);
    });

    test('configured list matches case/space-insensitively', () {
      expect(
          isPackageAllowed('  COM.GOOGLE.ANDROID.APPS.WALLETNFCREL  ',
              <String>[walletNfcPackageName]),
          isTrue);
      expect(
          isPackageAllowed(
              'com.other.bank', <String>[walletNfcPackageName]),
          isFalse);
    });

    test('blank package never matches a configured list', () {
      expect(isPackageAllowed('   ', <String>[walletNfcPackageName]), isFalse);
      expect(isPackageAllowed(null, <String>[walletNfcPackageName]), isFalse);
    });
  });

  group('normalizeNotificationText', () {
    test('collapses NBSP and narrow NBSP like plain spaces', () {
      expect(
        normalizeNotificationText('COP\u00A072,300.00'),
        'COP 72,300.00',
      );
      expect(
        normalizeNotificationText('COP\u202F72,300.00'),
        'COP 72,300.00',
      );
      expect(
        normalizeNotificationText('  COP\t72,300.00\nwith   card  '),
        'COP 72,300.00 with card',
      );
    });

    test('null becomes empty', () {
      expect(normalizeNotificationText(null), '');
    });
  });

  group('buildNotificationMessageString', () {
    test('keeps the legacy layout byte-identical', () {
      final String message = buildNotificationMessageString(
        packageName: walletNfcPackageName,
        hasRemoved: false,
        title: walletTitle,
        content: walletContent72300,
      );
      // Exact historical concatenation from getNotificationMessage.
      const String legacy = 'Package name: ' +
          walletNfcPackageName +
          '\nNotification removed: false\n\n----\n\nNotification Title: ' +
          walletTitle +
          '\n\nNotification Content: ' +
          walletContent72300;
      expect(message, legacy);
    });

    test('W-08: envelope carries raw title/content verbatim', () {
      // Templates are built from this debug list and matched against the same
      // envelope for live events, so both resolve to the same decision.
      final String message = buildNotificationMessageString(
        packageName: walletNfcPackageName,
        hasRemoved: false,
        title: walletTitle,
        content: walletContent15800,
      );
      expect(message, contains(walletTitle));
      expect(message, contains(walletContent15800));
      expect(message, contains('Notification removed: false'));
    });

    test('removed flag renders and stays template-matchable', () {
      final String message = buildNotificationMessageString(
        packageName: walletNfcPackageName,
        hasRemoved: true,
        title: walletTitle,
        content: walletContent15800,
      );
      expect(message, contains('Notification removed: true'));
      expect(message, contains('COP 15,800.00'));
    });
  });

  group('capRecentNotifications', () {
    test('W-13: 60 inserts stay bounded at 50, newest-first', () {
      final List<String> recent = <String>[];
      for (int i = 0; i < 60; i++) {
        recent.insert(0, 'message $i');
        capRecentNotifications(recent);
      }
      expect(recent.length, maxRecentNotifications);
      expect(recent.first, 'message 59');
      expect(recent.last, 'message 10');
    });

    test('short lists are untouched', () {
      final List<String> recent = <String>['a', 'b'];
      capRecentNotifications(recent);
      expect(recent, <String>['a', 'b']);
    });
  });

  group('notificationDedupeKey', () {
    test('W-04: distinct same-merchant amounts key differently', () {
      final String first = notificationDedupeKey(
        packageName: walletNfcPackageName,
        notificationId: 1,
        title: walletTitle,
        content: walletContent72300,
      );
      final String second = notificationDedupeKey(
        packageName: walletNfcPackageName,
        notificationId: 1,
        title: walletTitle,
        content: walletContent15800,
      );
      expect(first, isNot(equals(second)));
    });

    test('whitespace variants of one tap key identically', () {
      final String plain = notificationDedupeKey(
        packageName: walletNfcPackageName,
        notificationId: 7,
        title: walletTitle,
        content: walletContent72300,
      );
      final String nbsp = notificationDedupeKey(
        packageName: walletNfcPackageName,
        notificationId: 7,
        title: walletTitle,
        content: 'COP\u00A072,300.00 with E-card Mastercard ••1845',
      );
      expect(plain, nbsp);
    });

    test('W-07: swapped fields do not crash and key differently', () {
      final String normal = notificationDedupeKey(
        packageName: walletNfcPackageName,
        notificationId: 7,
        title: walletTitle,
        content: walletContent72300,
      );
      final String swapped = notificationDedupeKey(
        packageName: walletNfcPackageName,
        notificationId: 7,
        title: walletContent72300,
        content: walletTitle,
      );
      expect(swapped, isNot(equals(normal)));
    });

    test('null fields key without "null" text', () {
      final String key = notificationDedupeKey(
        packageName: walletNfcPackageName,
        notificationId: 7,
      );
      expect(key, isNot(contains('null')));
    });
  });

  group('NotificationDedupeCache', () {
    test('W-03: exact redelivery inside the window is suppressed', () {
      final NotificationDedupeCache cache = NotificationDedupeCache(
        dedupeWindow: Duration(minutes: 10),
      );
      const String key = 'pkg|1|COP 72,300.00';
      expect(cache.shouldProcess(key, nowMs: 0), isTrue);
      expect(cache.shouldProcess(key, nowMs: 1000), isFalse);
    });

    test('W-05: same content 25h later is treated as new', () {
      final NotificationDedupeCache cache = NotificationDedupeCache(
        dedupeWindow: Duration(minutes: 10),
      );
      const String key = 'pkg|1|COP 72,300.00';
      expect(cache.shouldProcess(key, nowMs: 0), isTrue);
      expect(cache.shouldProcess(key, nowMs: 25 * 3600 * 1000), isTrue);
    });

    test('default suppresses only update bursts, not later repeat purchases', () {
      final NotificationDedupeCache cache = NotificationDedupeCache();
      const String key = 'pkg|1|COP 72,300.00';
      expect(cache.shouldProcess(key, nowMs: 0), isTrue);
      expect(cache.shouldProcess(key, nowMs: 4999), isFalse);
      expect(cache.shouldProcess(key, nowMs: 5000), isTrue);
      expect(defaultNotificationDedupeWindow, Duration(seconds: 5));
    });

    test('W-04 logic: different amounts do not suppress each other', () {
      final NotificationDedupeCache cache = NotificationDedupeCache();
      expect(cache.shouldProcess('pkg|1|COP 72,300.00', nowMs: 0), isTrue);
      expect(cache.shouldProcess('pkg|1|COP 15,800.00', nowMs: 0), isTrue);
    });

    test('W-01/W-02 logic: removals never enter the cache', () {
      // Glue inserts only keys for events that pass shouldQueueNotification.
      // Model that contract: a removal is skipped without touching the cache,
      // so the later live post of the same purchase is still processed.
      final NotificationDedupeCache cache = NotificationDedupeCache();
      final String key = notificationDedupeKey(
        packageName: walletNfcPackageName,
        notificationId: 1,
        title: walletTitle,
        content: walletContent72300,
      );
      expect(
        shouldQueueNotification(
          hasRemoved: true,
          onGoing: false,
          packageName: walletNfcPackageName,
          title: walletTitle,
          content: walletContent72300,
        ),
        NotificationDecision.skippedRemoved,
      );
      expect(cache.contains(key), isFalse);
      expect(
        shouldQueueNotification(
          hasRemoved: false,
          onGoing: false,
          packageName: walletNfcPackageName,
          title: walletTitle,
          content: walletContent72300,
        ),
        NotificationDecision.process,
      );
      expect(cache.shouldProcess(key, nowMs: 0), isTrue);
    });

    test('entries are bounded by evicting the oldest', () {
      final NotificationDedupeCache cache = NotificationDedupeCache(
        dedupeWindow: Duration(days: 1),
        maxEntries: 3,
      );
      expect(cache.shouldProcess('a', nowMs: 0), isTrue);
      expect(cache.shouldProcess('b', nowMs: 0), isTrue);
      expect(cache.shouldProcess('c', nowMs: 0), isTrue);
      expect(cache.shouldProcess('d', nowMs: 0), isTrue);
      expect(cache.length, 3);
      expect(cache.contains('a'), isFalse);
      expect(cache.contains('d'), isTrue);
    });
  });
}
