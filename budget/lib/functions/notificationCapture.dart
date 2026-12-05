// Pure-Dart helpers for notification-based transaction capture.
//
// This file intentionally imports nothing (not even Flutter or the
// notification plugin) so it can be unit-tested with plain `dart` and reused
// from `pages/autoTransactionsPageEmail.dart` and `widgets/util/appLinks.dart`
// without pulling in UI deps.
//
// Traced event semantics (notification_listener_service 0.3.3, X-SLAYER):
// - The Android `NotificationListener` forwards BOTH posted and removed
//   notifications over the same broadcast stream. Posted events arrive via
//   `onNotificationPosted` with `hasRemoved == false`; dismissals arrive via
//   `onNotificationRemoved` with `hasRemoved == true`.
// - The stream is an EventChannel broadcast: events are delivered while the
//   Flutter engine is alive (foreground or backgrounded app). If the OS kills
//   the Cashew process, no Dart code runs and notifications from that window
//   are lost. There is no background isolate/foreground-service capture in
//   this codebase, so "works while killed" must NOT be promised.
// - Observed wallet-tap shape (sanitized): title `R24 CREPESYWAFFLES LAS`,
//   content `COP 72,300.00 with E-card Mastercard ••1845`, package
//   `com.google.android.apps.walletnfcrel`. A second tap posts the same title
//   with different content (`COP 15,800.00 ...`), so dedupe keys MUST include
//   the content: keying on merchant/title alone would merge distinct
//   purchases.
//
// Explicit scope decisions (review-driven, not claims):
// - Expanded/grouped text (bigText, notification text lines, summaries) is
//   NOT captured. The pinned plugin's native code only forwards EXTRA_TITLE
//   (<=100 chars) and EXTRA_TEXT (<=500 chars); no Dart-side helper can
//   recover fields the native side never sends. Receiving them would require
//   forking the external plugin's native code plus on-device proof, which is
//   outside this lane. Truncated or grouped summaries therefore flow to the
//   existing template matcher, which fails closed (no title/amount -> no
//   draft, "Parsing failed" state) instead of confabulating a transaction.
// - Package allowlist is an opt-in primitive, default allow-all. Existing
//   user ScannerTemplates match via `contains` against the message envelope
//   (which embeds the package name), and there is no per-template package
//   field — so a default-deny list would silently break working templates.
//   `isPackageAllowed` returns true for a null/empty allowlist (preserves all
//   existing templates) and only filters once the user explicitly configures
//   `notificationPackageAllowlist`. Privacy tradeoff, stated plainly:
//   default allow-all keeps HIGH-2 over-collection (every app's notification
//   text is held in memory, newest 50 only, cleared on opt-out, never
//   persisted or logged); restricting the list reduces that surface to the
//   chosen packages at the cost of the user maintaining it.
//
// Safety rule (preserved by callers): a captured notification only ever opens
// an `AddTransactionPage` draft for the user to confirm. Nothing here writes
// a financial transaction on its own, and the notification path must never
// use the `willPushRoute: false` silent-insert branch.

/// Package name observed for Google Wallet NFC tap notifications.
/// Documented for template authors; matching is NOT restricted to it by
/// default (see scope note above).
const String walletNfcPackageName = 'com.google.android.apps.walletnfcrel';

/// Maximum number of recent captures kept in memory for template debugging.
/// Bounded because entries are PII (merchant names, amounts, card last-4).
const int maxRecentNotifications = 50;

/// How long an identical notification key suppresses re-queueing.
///
/// Rationale: Android re-emits `onNotificationPosted` for updates/reconnects
/// within a short update burst. The plugin has no stable notification key or
/// timestamp, so a longer window could silently discard two real purchases at
/// the same merchant for the same amount. After five seconds, prefer a
/// user-confirmed duplicate draft over silently losing a legitimate payment.
const Duration defaultNotificationDedupeWindow = Duration(seconds: 5);

/// Upper bound of keys remembered by [NotificationDedupeCache].
const int defaultNotificationDedupeMaxEntries = 500;

/// Outcome of [shouldQueueNotification].
enum NotificationDecision {
  /// Live posted notification from an allowed package with usable text:
  /// may open a user-confirmed draft.
  process,

  /// Dismissal/removal event: never starts a draft.
  skippedRemoved,

  /// Ongoing (in-progress, non-dismissable) notification: not a purchase.
  skippedOngoing,

  /// Package not on the user-configured allowlist.
  skippedPackageNotAllowed,

  /// Title and content are both blank after normalization: nothing to match.
  skippedEmpty,
}

/// Replaces notification whitespace variants with a plain space and collapses
/// runs: NBSP (U+00A0), figure/en/em spaces, narrow NBSP (U+202F), tabs,
/// newlines, etc. Used for dedupe keys and emptiness checks only; the raw
/// message string kept for template matching is left verbatim.
String normalizeNotificationText(String? input) {
  if (input == null) return '';
  // Includes: \t \n \r \f \v, space, NBSP, OGHAM, en/em/figure/thin/hair
  // spaces, narrow NBSP, ideographic space, zero-width space/BOM as padding.
  const String pattern =
      '[\\s\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF]+';
  return input.replaceAll(RegExp(pattern), ' ').trim();
}

/// Returns true when [input] carries no usable text after normalization.
bool isNotificationTextEmpty(String? input) =>
    normalizeNotificationText(input).isEmpty;

/// Builds the debug/match string stored in `recentCapturedNotifications`.
///
/// The layout is byte-identical to the historical `getNotificationMessage`
/// format so existing ScannerTemplates (which match via `contains`) keep
/// working. The raw [title] and [content] appear verbatim, so a template
/// built from this debug list resolves identically on live events.
String buildNotificationMessageString({
  required String packageName,
  required bool hasRemoved,
  String? title,
  String? content,
}) {
  // `?? ''` (never `$var` interpolation of a null): a null field must yield
  // no text, never the literal string "null" (which could match a template).
  return 'Package name: $packageName\n'
      'Notification removed: $hasRemoved\n'
      '\n----\n\n'
      'Notification Title: ${title ?? ''}\n\n'
      'Notification Content: ${content ?? ''}';
}

/// Truncates [items] (newest-first) to at most [max] entries, dropping the
/// oldest tail. Shared by the notification stream path and the app-links
/// debug path so the in-memory recent list (PII) is bounded in BOTH insertion
/// paths — `Iterable.take` does NOT mutate and must not be used here.
void capRecentNotifications(List<String> items,
    {int max = maxRecentNotifications}) {
  if (items.length > max) {
    items.removeRange(max, items.length);
  }
}

/// Parses the raw `notificationPackageAllowlist` setting value into a list of
/// package names, or null when unset/unusable (which means allow-all).
/// A single string is accepted as a one-entry list. Entries that are blank
/// are dropped; an empty result still means allow-all so that clearing the
/// setting (or a malformed value) can never silently block existing user
/// templates — it only widens, never narrows, matching.
List<String>? parsePackageAllowlist(dynamic value) {
  if (value == null) return null;
  if (value is String) {
    final String single = value.trim();
    return single.isEmpty ? null : <String>[single];
  }
  if (value is List) {
    final List<String> entries = <String>[];
    for (final dynamic entry in value) {
      if (entry is String && entry.trim().isNotEmpty) {
        entries.add(entry);
      }
    }
    return entries.isEmpty ? null : entries;
  }
  return null;
}

/// Returns true when [packageName] may be processed under [allowlist].
///
/// A null or empty allowlist allows everything: this preserves all existing
/// user templates by default (no silent blocking). A configured allowlist is
/// matched by normalized exact (case-insensitive) package name; a blank
/// package name never matches a non-empty allowlist.
bool isPackageAllowed(String? packageName, List<String>? allowlist) {
  if (allowlist == null || allowlist.isEmpty) return true;
  final String package = normalizeNotificationText(packageName).toLowerCase();
  if (package.isEmpty) return false;
  for (final String entry in allowlist) {
    if (package == normalizeNotificationText(entry).toLowerCase()) return true;
  }
  return false;
}

/// Decides whether a notification event may start a user-confirmed draft.
///
/// - Removed (dismissed) events are always skipped: only live posted
///   notifications count.
/// - Ongoing notifications are skipped: they describe in-progress state,
///   not a completed tap. Wallet tap-to-pay posts are non-ongoing.
/// - Packages outside the user-configured allowlist are skipped (default
///   allow-all preserves existing templates; see [isPackageAllowed]).
/// - Events with no usable title/content text are skipped.
NotificationDecision shouldQueueNotification({
  required bool hasRemoved,
  required bool onGoing,
  String? packageName,
  List<String>? allowlist,
  String? title,
  String? content,
}) {
  if (hasRemoved) return NotificationDecision.skippedRemoved;
  if (onGoing) return NotificationDecision.skippedOngoing;
  if (!isPackageAllowed(packageName, allowlist)) {
    return NotificationDecision.skippedPackageNotAllowed;
  }
  if (isNotificationTextEmpty(title) && isNotificationTextEmpty(content)) {
    return NotificationDecision.skippedEmpty;
  }
  return NotificationDecision.process;
}

/// Builds the dedupe key for one notification event.
///
/// The key binds package + Android notification id + the FULL normalized
/// text body. Two taps at the same merchant with different amounts (e.g.
/// `COP 72,300.00 ...` vs `COP 15,800.00 ...`) therefore key differently and
/// are never merged, while byte-identical re-posts (listener reconnects,
/// notification updates) collapse to one key.
String notificationDedupeKey({
  required String packageName,
  required int notificationId,
  String? title,
  String? content,
}) {
  final String body = normalizeNotificationText(
    '${(title ?? '').trim()}\n${(content ?? '').trim()}',
  );
  final String package = normalizeNotificationText(packageName);
  return '$package|$notificationId|$body';
}

/// Time-windowed LRU of recently seen dedupe keys.
///
/// `shouldProcess` returns true the first time a key is seen (and records
/// it), false for repeats inside [dedupeWindow]. Repeats after the window are
/// treated as new (e.g. the same receipt re-posted the next day). At most
/// [maxEntries] keys are remembered; the oldest are evicted first.
///
/// IMPORTANT: only keys for events that passed [shouldQueueNotification]
/// must be inserted. Skipped events (removals, blocked packages, empties)
/// never enter the cache, so a removal can never suppress the later live
/// post of the same purchase.
///
/// `nowMs` is injectable so the window logic is testable without clocks.
class NotificationDedupeCache {
  NotificationDedupeCache({
    this.dedupeWindow = defaultNotificationDedupeWindow,
    this.maxEntries = defaultNotificationDedupeMaxEntries,
  });

  final Duration dedupeWindow;
  final int maxEntries;

  final Map<String, int> _seenAtMs = <String, int>{};

  /// Number of keys currently remembered (for tests/debugging).
  int get length => _seenAtMs.length;

  bool contains(String key) => _seenAtMs.containsKey(key);

  /// Returns true if [key] should be processed now; records first sightings.
  /// Exactly-`dedupeWindow`-old entries count as expired.
  bool shouldProcess(String key, {int? nowMs}) {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final int? seenAt = _seenAtMs[key];
    if (seenAt != null && now - seenAt < dedupeWindow.inMilliseconds) {
      return false;
    }
    // Refresh the sighting (re-insertion also keeps eviction order fresh).
    _seenAtMs.remove(key);
    _seenAtMs[key] = now;
    while (_seenAtMs.length > maxEntries) {
      _seenAtMs.remove(_seenAtMs.keys.first);
    }
    return true;
  }

  /// Forgets all remembered keys (e.g. tests, template resets).
  void clear() => _seenAtMs.clear();
}
