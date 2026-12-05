# Cashew integration verification

Base: `jameskokoska/Cashew` `main` (`9cfbe50c`).
Toolchain verified: Flutter 3.50.2 / Dart 3.14.2.

## Component fork PRs (upstream restricts new PR creation)
- PR #1 (`fix/locale-amount-parsing`, `69e4f9c4`): **27/27 real Flutter tests passed** (`test/transactionAmountParsing_test.dart`).
- PR #2 (`fix/wallet-notification-capture`, `4f1062c4`): **30/30 real Flutter tests passed** (`test/notificationCapture_test.dart`), including the 5-second dedupe burst boundary (4999ms/5000ms) and later identical-purchase acceptance.
- PR #3 (`feat/openai-compatible-intelligence`, `1954cef6`): **145/145 mocked checks passed** (`dart test/aiProviderClient_test.dart`) and **1/1 real loopback transport test passed** (`dart test/aiProviderIoTransport_local_test.dart`, confirming unauthenticated localhost requests omit `Authorization`).
- `chore/flutter-test-compat` (`bc594009`): integration/test-compat only (`flutter_test` dev dep + `dependency_overrides: intl: ^0.20.3` for Flutter 3.50.2).

## Combined verification (`integration/all-cashew`)
- `flutter pub get`: resolved cleanly (`intl 0.20.3` overridden); upstream `budget/analysis_options.yaml` kept unmodified.
- `flutter test --no-pub test/transactionAmountParsing_test.dart test/notificationCapture_test.dart`: **57/57 passed** (`00:00 +57: All tests passed!`).
- `dart test/aiProviderClient_test.dart`: **`passed=145 failed=0`**.
- `dart test/aiProviderIoTransport_local_test.dart`: **`DartIoAiTransport localhost integration: PASS (no auth header)`**.
- `dart analyze` on all 10 touched Dart files: **0 errors, 0 warnings** (0 issues on all 8 new/test files; 4 pre-existing `deprecated_member_use` infos on untouched lines in `lib/pages/autoTransactionsPageEmail.dart` lines 26, 1008, 1013 and `lib/widgets/util/appLinks.dart` line 21).

## Final safety decisions
- Notification update dedupe lasts 5 seconds (`NotificationDedupeCache`, in-memory, max 500 entries). Later possible duplicate purchases produce a user-confirmed draft rather than being silently discarded.
- Notification capture always routes to user-confirmed `AddTransactionPage` (`willPushRoute: true`) and never silently writes a financial transaction.
- Provider transport is an inert, opt-in, web-safe foundation with zero production callers, active in-flight cancellation, and explicit-local keyless inference; it is not an AI insights UI or legacy-Gemini integration.

## Residual limitations
- Android/Pixel on-device notification behavior (live Wallet tap, dismissal non-duplication, reconnect dedupe, and OS process-death limits) still requires an on-device QA check; process death clears the in-memory dedupe cache.
- Pinned `notification_listener_service ^0.3.3` does not expose ongoing status (`onGoing: false` is currently hardcoded at the call site) or expanded/grouped text (`bigText`/`textLines`), so neither is claimed.
- Provider `AiKeyStore` is an abstract secure-storage interface with zero production callers yet; UI/settings wiring and `flutter_secure_storage` belong to a follow-up lane.
- `dependency_overrides: intl: ^0.20.3` is integration/test-compat only for Flutter 3.50.2 and is not committed in feature PRs #1–#3; existing upstream `archive 3.3.7` advisories remain out of scope.
- Locale single-separator 3-digit grouping (`12.500` -> `12500`) is structural (not device-locale driven), and template markers remain byte-exact `indexOf` (case-sensitive).
