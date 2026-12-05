# Wallet lane result — fix/wallet-notification-capture

Commit: `aad7a9a9` — "fix(wallet): capture live posted notifications, skip
removals, dedupe repeats" (4 files, +722/−12; includes review-fix amend).
Branch: `fix/wallet-notification-capture`. No pushes/PRs (per contract).

This revision also answers the independent security/fixture reviews
(`review-security.md`, `review-fixtures.md`). Each finding below is mapped to
its fixture ID and to the exact code/test that closes it.

## 1. Traced event semantics (read, not assumed)

Plugin: `notification_listener_service ^0.3.3` (X-SLAYER). Dart API
(`notification_event.dart`, `notification_listener_service.dart`) plus the
native `NotificationListener.java` / `NotificationUtils.java` were read from
the upstream repo.

- One stream, two event kinds. The Android service calls
  `handleNotification(sbn, false)` from `onNotificationPosted` and
  `handleNotification(sbn, true)` from `onNotificationRemoved`; both cross
  the same EventChannel as `ServiceNotificationEvent`. Dart MUST branch on
  `hasRemoved`. The old `onNotification` did not: every dismissal queued a
  duplicate draft. Fixed (W-01): removals return early, are not stored, and
  never enter the dedupe cache — so a removal can never suppress the later
  live post of the same purchase (W-02, tested at logic level).
- Delivery vs process lifetime. The stream delivers while the Flutter engine
  is alive (foreground or backgrounded app). If the OS kills the Cashew
  process, no Dart code runs and that window is lost. No foreground-service
  capture exists here, so "works while killed" is NOT claimed (INFO/W-11).
  The testable part (permission/toggle/subscription lifecycle) is preserved
  in code; background delivery stays an explicit device gate for QA.
- Wallet-tap shape. Same title `R24 CREPESYWAFFLES LAS` with different
  content per tap (`COP 72,300.00 ...` vs `COP 15,800.00 ...`), package
  `com.google.android.apps.walletnfcrel`. Dedupe keys bind package +
  Android notification id + FULL normalized text: identical re-posts
  (updates, reconnects) collapse (W-03); distinct purchases never merge
  (W-04). Same content after the window (tested at 25h, W-05) is treated as
  new. Same-merchant/same-amount taps inside the 10-minute window are the one
  documented edge (second tap suppressed); over-queueing is preferred
  elsewhere because drafts are user-confirmed, never silent saves.

## 2. What changed (wallet lane only)

- NEW `budget/lib/functions/notificationCapture.dart` — pure Dart, zero
  imports: `normalizeNotificationText` (NBSP/narrow-NBSP/unicode-space
  folding), `isNotificationTextEmpty`, `buildNotificationMessageString`
  (byte-identical legacy layout, verified by test, W-08),
  `capRecentNotifications` (shared bound for BOTH insertion paths, W-13),
  `parsePackageAllowlist` + `isPackageAllowed` (opt-in allowlist, default
  allow-all, W-06), `shouldQueueNotification` (process / skippedRemoved /
  skippedOngoing / skippedPackageNotAllowed / skippedEmpty),
  `notificationDedupeKey`, time-windowed LRU `NotificationDedupeCache`
  (default 10-min window, 500 entries, injectable clock). No locale-helper
  edits; no provider/settings redesign.
- `budget/lib/pages/autoTransactionsPageEmail.dart` only: `onNotification`
  gates on `shouldQueueNotification` (with the opt-in
  `notificationPackageAllowlist` setting, absent = allow-all), dedupes via a
  module-level cache, truncates via `capRecentNotifications`, calls
  `queueTransactionFromMessage(..., willPushRoute: true)` explicitly
  (W-12: notification drafts are ALWAYS user-confirmed `AddTransactionPage`;
  the silent-insert `false` branch is never used here). `getNotificationMessage`
  keeps its signature and delegates to the helper. Settings copy fixed
  ("posted while the app is running", not "dismissed"). Opt-out AND
  denied-permission paths now `recentCapturedNotifications.clear()` — disable
  drops retained PII (MEDIUM-2).
- `budget/lib/widgets/util/appLinks.dart` only: `processMessageToParse` uses
  the same `capRecentNotifications` (fixes the twin `take(50)` no-op; both
  insertion paths bounded, newest 50, in memory only, never logged).
- NEW `budget/test/notificationCapture_test.dart` — 24 flutter_test cases
  pinning W-01…W-08, W-13, W-14 plus allowlist/parse/LRU behavior.

## 3. Review findings — disposition

- HIGH-1 (silent saves): wallet notification path uses `willPushRoute: true`
  explicitly; no new silent-save branch, no email-path changes. The `false`
  branch and the Gmail auto-insert remain as found (out of lane, flagged).
- HIGH-2 (over-collection): opt-in `notificationPackageAllowlist`
  enforcement point added, but the DEFAULT is allow-all. Reason: existing
  ScannerTemplates match via `contains` on the envelope and there is no
  per-template package field, so default-deny would silently break working
  templates. Privacy tradeoff, stated plainly: default keeps all-app
  notification text in memory (newest 50, cleared on opt-out, never
  persisted/logged); configuring the list narrows that surface to chosen
  packages. Consent copy describes "posted while running"; revoke (toggle
  off) cancels the subscription AND clears retained text.
- MEDIUM-2 (unbounded PII): closed in both paths with shared tested helper
  + clear-on-disable.
- MEDIUM-3 (removed/dedup): closed; keys include content (never amount
  alone), removals never cached.
- MEDIUM-4 (expanded/grouped text): explicitly SCOPED OUT, not claimed.
  The pinned plugin's native code only forwards `EXTRA_TITLE`/`EXTRA_TEXT`;
  no Dart change can recover `bigText`/text-lines, and forking the external
  plugin's native code plus on-device proof is outside this lane. The helper
  models title+content only; truncated/grouped summaries fail closed at the
  template matcher (no title/amount → no draft). Documented here and in code.
- W-12 (user-confirmed route): explicit `willPushRoute: true` at the call
  site with a comment forbidding `false`; no silent insert reachable.
- W-14 (null events): helper takes nullable fields; null/blank → reject, and
  message/key builders emit `""`, never the literal `"null"` (tested).
  The plugin's `fromMap` already defaults missing fields to `""`.
- W-07 (swapped fields): no crash, keys differ (tested).
- MEDIUM-5/locale, provider lanes: untouched (other lanes' scope).

## 4. Verification (exact)

- `dart analyze budget/lib/functions/notificationCapture.dart` →
  `No issues found!`
- Standalone plain-`dart` runner mirroring every committed test assertion
  (helper is import-free, so it runs without package resolution):
  41/41 PASS, `ALL CHECKS PASSED`.
- `flutter test test/notificationCapture_test.dart` and
  `flutter pub get` FAIL pre-existing and unrelated (no deps added by this
  lane): `intl ^0.18.1` vs `easy_localization → flutter_localizations →
  intl ^0.20.3` under installed Flutter 3.50.2. The committed `flutter_test`
  file follows repo convention and runs wherever `pub get` succeeds
  (CI/pinned SDK). Reported, not worked around (no dependency smuggling).
- Real Android device proof: NOT available here — no device, no
  `walletnfcrel` traffic. Code tests above are green; on-device confirmation
  (live tap posts draft, dismissal posts none, reconnect re-post dedupes,
  background-delivery limits) remains a QA device gate.
